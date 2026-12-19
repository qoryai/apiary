defmodule ApiaryWeb.PolicyLive.ShowTest do
  use ApiaryWeb.ConnCase, async: true

  # The security policy: left out of a run without the security feature.
  @moduletag needs: :security

  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [tool_invocation_data: 1]
  import Apiary.RunListFixtures
  import Apiary.Midnight

  alias Apiary.Policy
  alias Apiary.Runs.RunApi
  alias ApiaryWeb.PolicyLive.Common

  setup :register_and_log_in_user

  # The coalescing window of a reload is none here, so a broadcast is followed by its
  # reload as the next message and no test waits.
  setup do
    Application.put_env(:apiary, ApiaryWeb.PolicyLive, reload_window: 0, nav_window: 0)
    :ok
  end

  defp open(conn, scope, rest \\ "/policy") do
    {:ok, view, _html} = live(conn, workspace_path(scope, rest))
    render_async(view, 5_000)
    view
  end

  # An element's text as it is read: unlike text/2, its tags add no space.
  defp name(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp attribute(view, selector, name) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute(name)
    |> hd()
  end

  # What the Document view's Download saves: the bytes its data URI carries.
  defp downloaded(view) do
    "data:application/json;base64," <> data = attribute(view, "#version-download", "href")
    Base.decode64!(data)
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace("&#39;", "'")
    |> String.replace("&quot;", "\"")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  # The New rule page opens from Add rule, a patch: a test that types into it opens it first.
  defp compose(view) do
    unless has_element?(view, "#policy-rule-form") do
      view |> element("#policy-rules-add") |> render_click()
    end

    view
  end

  defp type(view, params) do
    compose(view)
    view |> form("#policy-rule-form", rule: params) |> render_change()
  end

  defp add(view), do: view |> form("#policy-rule-form") |> render_submit()

  defp hosts(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#policy-rules .q-host")
    |> Enum.map(&(LazyHTML.text(&1) |> String.trim()))
  end

  defp rule(scope, host), do: Enum.find(Policy.list_rules(scope, nil), &(&1.host == host))

  # The mode's choices: Change mode opens them, where they are shut; a pick only selects.
  defp pick_mode(view, mode) do
    if has_element?(view, "#policy-mode-change") do
      view |> element("#policy-mode-change") |> render_click()
    end

    view |> form("#policy-mode-form", %{"mode" => mode}) |> render_change()
    view
  end

  defp set_mode(view), do: view |> form("#policy-mode-form") |> render_submit()

  # Let through, then each refused by the wall, or a host no rule can name; and one a rule
  # can allow, flags.example.
  defp unchangeable_egress do
    [
      %{"host" => "Files.CDN.example.", "decision" => "allowed", "rule" => ""},
      %{"host" => "Files.CDN.example.", "decision" => "denied", "rule" => "wall:host-form"},
      %{"host" => "metadata.internal", "decision" => "allowed", "rule" => ""},
      %{"host" => "metadata.internal", "decision" => "denied", "rule" => "wall:own-address"},
      %{"host" => "docs.example", "path" => "/a/%2e%2e/b", "decision" => "allowed", "rule" => ""},
      %{
        "host" => "docs.example",
        "path" => "/a/%2e%2e/b",
        "decision" => "denied",
        "rule" => "",
        "path_rule" => "wall:ambiguous-path"
      },
      %{"host" => "10.0.0.012", "decision" => "allowed", "rule" => ""},
      %{"host" => "flags.example", "decision" => "allowed", "rule" => ""}
    ]
  end

  defp unchangeable_hosts,
    do: ["Files.CDN.example.", "metadata.internal", "docs.example", "10.0.0.012"]

  # The ids of the page's parts in their order, for where the card is.
  defp order(view, ids) do
    html = render(view)
    Enum.map(ids, fn id -> :binary.match(html, ~s(id="#{id}")) end)
  end

  defp as_member(%{scope: scope}) do
    %{user: member} = member_fixture(scope, :member)
    log_in_user(build_conn(), member)
  end

  test "requires sign-in", %{scope: scope} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/#{scope.organisation}/#{scope.workspace}/policy")
  end

  describe "in the frame" do
    test "the page's header and its tabs; the sidebar's lists never carry a target", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      assert has_element?(view, "#policy-header-title", "Policy")

      assert text(view, "#policy-header-description") ==
               "What the runs of this workspace may reach through the gateway."

      assert has_element?(view, "#policy-header-actions #policy-export-button")
      assert has_element?(view, "#policy-tabs-rules[aria-current=page]", "Rules")
      # A software workspace reads Targets as Repositories.
      assert has_element?(view, "#policy-tabs-targets", "Repositories")
      assert has_element?(view, "#policy-tabs-history", "History")
      assert has_element?(view, "#policy-tabs-document", "Document")

      # The Security policy is not narrowed: its sidebar entry, and the lists', link plainly.
      for {key, path} <- [policy: "/policy", runs: "/runs", network: "/network"] do
        assert has_element?(view, "#nav-#{key}[href='#{workspace_path(scope, path)}']")
      end

      refute has_element?(view, "#nav-runs[aria-label]")

      view |> element("#policy-tabs-history") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/history"))
      assert has_element?(view, "#policy-tabs-history[aria-current=page]")
    end

    test "the breadcrumb ends with Policy, the page itself, on each of its tabs", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})

      for rest <- ["/policy", "/policy/targets", "/policy/history", "/policy/document"] do
        view = open(conn, scope, rest)
        assert crumbs(view) == [{"Policy", nil}]
        assert has_element?(view, "#breadcrumb [aria-current=page]", "Policy")
      end

      # A version opened from the history is a page under Policy: Policy leads back.
      assert crumbs(open(conn, scope, "/policy/versions/1")) == [
               {"Policy", workspace_path(scope, "/policy")},
               {"Version 1", nil}
             ]
    end
  end

  describe "a new workspace" do
    test "shows version 1: no rules, the pill, the document, Export and the mode word",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)

      assert has_element?(view, "#nav-policy[aria-current=page]")
      assert text(view, "#nav-policy-mode") == "observe"
      assert has_element?(view, "h2", "No rules yet")

      assert text(view, "#policy-empty") =~
               "With no rules, runs reach everything and every connection is recorded."

      assert has_element?(view, "#policy-version-pill-copy[data-copy^='sha256=']")
      assert has_element?(view, "a#policy-export-button")
      refute has_element?(view, "#policy-export-why")

      assert text(view, "#policy-first-version") ==
               "Version 1 is what machines are served now: observe, with no rules."

      assert has_element?(view, "#policy-tabs a", "Document")
      assert text(view, "#policy-mode-value") == "Observe"
      refute render(view) =~ "first change"
      refute render(view) =~ "local policy"

      # A card that states the mode, not a control: no radio until Change mode opens them.
      assert has_element?(view, "section#policy-mode.q-modecard[aria-labelledby=policy-mode-h]")
      assert name(view, "#policy-mode-h") == "Mode: Observe"
      assert text(view, "#policy-mode-source") == "Workspace default"
      assert has_element?(view, "#policy-mode .q-modecard-tile .hero-eye")

      assert text(view, "#policy-mode-effect") =~
               "What no rule names is let through and recorded; a deny rule holds."

      refute has_element?(view, "#policy-mode [role=radio]")
      refute has_element?(view, "#policy-mode input")
      assert has_element?(view, "#policy-mode-change[aria-expanded=false]", "Change mode")
    end

    test "removing the last rule gives the focus to adding the first", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})
      view = open(conn, scope)

      view
      |> element("#rule-#{rule(scope, "api.example").id}-menu button", "Remove")
      |> render_click()

      assert has_element?(view, "#policy-first-rule")
      assert_push_event(view, "policy:focus", %{id: "policy-first-rule"})
    end

    test "a workspace type with no repository shows version 1 with no word of one", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, with_domain(scope, "example"))

      assert text(view, "#policy-first-version") ==
               "Version 1 is what machines are served now: observe, with no rules."

      refute view |> element("#policy-first-version") |> render() =~ ~r/repositor/i
      assert has_element?(view, "#policy-tabs a", "Document")
    end

    test "history and document show version 1 with no person; a later version keeps both", %{
      conn: conn,
      scope: scope
    } do
      {:ok, history, _html} = live(conn, workspace_path(scope, "/policy/history"))
      history = render_async(history, 5_000) && history

      assert text(history, "#history-list") =~ "Version 1: observe, with no rules"
      refute text(history, "#history-list") =~ "changed the policy"
      assert text(history, "#history-summary") =~ "1 change"
      assert text(history, "#history-summary") =~ "1 version"

      {:ok, document, _html} = live(conn, workspace_path(scope, "/policy/document"))
      render_async(document, 5_000)

      strip = text(document, "#version-strip")
      refute strip =~ "Changed by"
      refute strip =~ "Change"
      assert strip =~ "Rendered"
      assert strip =~ "Digest"
      assert text(document, "#policy-version") =~ "Version 1: observe, with no rules"
      refute text(document, "#policy-version") =~ "Changed by"

      assert has_element?(
               document,
               ~s(#ver-1 .truncate[title="Version 1: observe, with no rules"])
             )

      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, later, _html} = live(conn, workspace_path(scope, "/policy/document"))
      render_async(later, 5_000)

      strip = text(later, "#version-strip")
      assert strip =~ "Changed by"
      assert strip =~ "Change"
    end

    test "a row written at boot reads as one written at creation", %{
      conn: conn,
      scope: scope
    } do
      no_policy_version!(scope.workspace)
      assert %{written: 1} = Policy.first_versions()

      {:ok, history, _html} = live(conn, workspace_path(scope, "/policy/history"))
      render_async(history, 5_000)
      assert text(history, "#history-list") =~ "Version 1: observe, with no rules"

      {:ok, document, _html} = live(conn, workspace_path(scope, "/policy/document"))
      render_async(document, 5_000)
      strip = text(document, "#version-strip")
      refute strip =~ "Changed by"
      refute strip =~ "Change"
    end

    test "with no row, shows no version, no Export and no document", %{conn: conn, scope: scope} do
      no_policy_version!(scope.workspace)
      view = open(conn, scope)

      assert has_element?(view, "h2", "No rules yet")
      assert text(view, "#policy-version-pill") == "No version yet"
      refute has_element?(view, "#policy-export-button")
      refute has_element?(view, "#policy-first-version")
      refute has_element?(view, "#policy-tabs a", "Document")
    end

    test "with no row, shows no mode and has no line of what runs reach",
         %{conn: conn, scope: scope} do
      no_policy_version!(scope.workspace)
      view = open(conn, scope)

      assert name(view, "#policy-mode-h") == "Mode"
      refute has_element?(view, "#policy-mode-value")
      refute has_element?(view, "#policy-mode-source")
      refute text(view, "#policy-mode-effect") =~ "What no rule names"
      assert has_element?(view, "#policy-mode .q-modecard-tile")
      refute has_element?(view, "#policy-mode .q-modecard-tile [class*=hero-]")

      empty = text(view, "#policy-empty")
      assert empty =~ "This workspace has no policy version yet."
      refute empty =~ "With no rules"

      view |> element("#policy-mode-change") |> render_click()
      assert has_element?(view, "input#policy-mode-opt-observe[type=radio]")
      refute has_element?(view, "#policy-mode-current")
      refute has_element?(view, "#policy-mode-now")
    end

    test "the first rule makes version 2", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)
      view |> element("#policy-first-rule") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/rules/new"))
      assert has_element?(view, "#policy-rule-form")

      type(view, %{host: "api.example"})
      add(view)

      assert has_element?(view, "#policy-rules tr.q-fresh", "api.example")
      assert text(view, "#policy-rules tr.q-fresh") =~ "New in v2"
      assert has_element?(view, "#policy-version-pill-copy[data-copy^='sha256=']")
      assert has_element?(view, "a#policy-export-button")
      refute has_element?(view, "#policy-first-version")
      assert has_element?(view, "#policy-tabs a", "Document")
      assert text(view, "#flash-info") =~ "api.example is allowed for the workspace. Version 2."
      assert text(view, "#policy-announce") == "Rule added. Version 2."
      assert text(view, "#nav-policy-mode") == "observe"
    end
  end

  # The New rule page: what the form reads back and refuses, on the workspace's policy.
  # The page itself (its parts, focus, Cancel, the return to the list) is rule_form_test's.
  describe "the New rule page" do
    test "opens from Add rule with the hint and the button on, and Cancel leaves it",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      refute has_element?(view, "#policy-rule-form")
      view |> element("#policy-rules-add") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/rules/new"))

      assert text(view, "#policy-rule-host-hint") =~ "The name runs connect to, in lower case"
      refute has_element?(view, "#policy-rule-add[disabled]")

      view |> element("#policy-rule-save-cancel") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy"))
      refute has_element?(view, "#policy-rule-form")
    end

    @tag needs: :path_rules
    test "reads a host, a suffix and paths back before saving", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      type(view, %{host: "api.example", paths: ""})

      assert text(view, "#policy-rule-reads") == "Allow api.example , on every path."
      refute has_element?(view, "#policy-rule-add[disabled]")

      type(view, %{host: "*.internal.example", paths: ""})

      assert text(view, "#policy-rule-reads") =~
               "Allow every host below internal.example , on every path. It does not allow internal.example itself."

      type(view, %{host: "api.example", paths: "/v1/* /health"})

      assert text(view, "#policy-rule-reads") =~
               "Allow api.example on 2 paths : everything below /v1/ , and /health exactly."
    end

    @tag needs: :path_rules
    test "a deny reads back, and takes no paths", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      type(view, %{action: "deny", host: "telemetry.example"})

      assert text(view, "#policy-rule-reads") =~ "Deny telemetry.example ."
      refute has_element?(view, "#policy-rule-paths")
      assert has_element?(view, "#policy-rule-paths-deny")

      add(view)
      assert has_element?(view, "#policy-rules .q-mark-no")
      assert rule(scope, "telemetry.example").action == "deny"
    end

    test "a URL is not a host, and the error under Host offers the repair",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      type(view, %{host: "https://API.Example:443/v1/messages"})

      assert text(view, "#policy-rule-host-error") =~
               "A rule names a host and nothing else: lower case, no scheme, no port, no path."

      assert has_element?(view, "#policy-rule-host[aria-invalid=true]")
      refute has_element?(view, "#policy-rule-add[disabled]")

      view
      |> element("#policy-rule-host-error button", "Use api.example with the path /v1/messages")
      |> render_click()

      assert text(view, "#policy-rule-reads") =~ "Allow api.example on 1 path"
    end

    @tag needs: :path_rules
    test "says what is wrong in the contract's grammar", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      type(view, %{host: "api.*.example", paths: "/v1/*/files?x=1"})
      assert text(view, "#policy-rule-host-error") =~ "*. may only lead a host"
      assert text(view, "#policy-rule-paths-error") =~ "A path starts with /"
      assert has_element?(view, "#policy-rule-paths[aria-invalid=true]")

      type(view, %{host: "-api.example", paths: ""})
      assert text(view, "#policy-rule-host-error") =~ "Each part of a host is 1 to 63 letters"

      type(view, %{host: "10.0.0.12:8080", paths: ""})
      assert text(view, "#policy-rule-host-error") =~ "An address is written like a host"
    end

    test "the same rule again is an error with a link to it", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      type(view, %{host: "registry.example"})

      assert text(view, "#policy-rule-host-error") =~
               "registry.example is already allowed for the workspace"

      add(view)
      assert_push_event(view, "policy:focus", %{id: "policy-rule-host"})
      assert length(Policy.list_rules(scope, nil)) == 1

      view |> element("#policy-rule-host-error button", "Show it") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?rule=registry.example"))
      assert has_element?(view, "tr.q-ruled", "registry.example")
    end

    test "the opposite rule is replaced, and the button says so", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "gitlab.example"})
      view = open(conn, scope)

      type(view, %{action: "deny", host: "gitlab.example"})

      assert text(view, "#policy-rule-reads") =~
               "gitlab.example is allowed for the workspace. Adding this deny replaces that rule."

      assert text(view, "#policy-rule-add") == "Replace with deny"
    end

    @tag needs: :path_rules
    test "a host held to paths is not opened without saying so", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example", paths: ["/v1/*"]})
      view = open(conn, scope)

      type(view, %{host: "api.example", paths: ""})
      assert text(view, "#policy-rule-paths-error") =~ "api.example is held to /v1/*"
      add(view)
      assert rule(scope, "api.example").paths == ["/v1/*"]

      view |> element("#policy-rule-paths-error button", "Every path") |> render_click()
      assert text(view, "#policy-rule-reads") =~ "Saving changes its paths to every path"
      add(view)

      assert rule(scope, "api.example").paths == nil
    end

    test "a host an allowed suffix covers is a note, and can be saved", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.internal.example"})
      view = open(conn, scope)

      type(view, %{host: "tax.internal.example"})
      assert text(view, "#policy-rule-reads") =~ "Already allowed by *.internal.example"
      assert has_element?(view, "#policy-rule-preview.q-rule-preview-note")
      add(view)
      assert rule(scope, "tax.internal.example")
    end

    test "accepts a deny under an allowed suffix, and says the suffix still allows the rest",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.cdn.example"})
      view = open(conn, scope)

      type(view, %{action: "deny", host: "files.cdn.example"})

      refute has_element?(view, "#policy-rule-host-error")
      assert text(view, "#policy-rule-reads") =~ "It is denied in either mode, observe too."

      assert text(view, "#policy-rule-reads") =~
               "*.cdn.example still allows the other hosts below it."

      add(view)

      assert %{allow: ["*.cdn.example"], deny: ["files.cdn.example"]} =
               Policy.effective(scope, nil)
    end

    test "a pasted list fills Host with the first and queues the rest",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = compose(open(conn, scope))

      render_hook(view, "rule_paste", %{"hosts" => ["a.example", "b.example", "c.example"]})
      assert text(view, "#policy-rule-queued") == "2 more to add"

      add(view)
      assert rule(scope, "a.example")
      assert text(view, "#policy-rule-queued") == "1 more to add"
      assert text(view, "#policy-rule-reads") =~ "Allow b.example"
    end

    test "what the domain refuses is shown as it says it", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.cdn.example", paths: ["/v1/*"]})
      view = open(conn, scope)

      type(view, %{host: "files.cdn.example"})
      add(view)

      assert text(view, "#policy-rule-write-error") =~ "held to paths"
      refute rule(scope, "files.cdn.example")
    end
  end

  describe "the rules" do
    setup %{scope: scope} do
      {:ok, _} = Policy.deny(scope, nil, %{host: "*.paste.example", locked: true})
      {:ok, _} = Policy.allow(scope, nil, %{host: "github.example"})
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.github.example"})
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example", paths: ["/v1/*"]})
      :ok
    end

    test "locked first, then deny, then allow, a suffix beside the hosts below it",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)

      assert hosts(view) == [
               "*.paste.example",
               "api.example",
               "github.example",
               "*.github.example"
             ]

      # The views count every rule; All is current when no other is.
      assert text(view, "#policy-rules-view-all") == "All 4"
      assert text(view, "#policy-rules-view-allowed") == "Allowed 3"
      assert text(view, "#policy-rules-view-denied") == "Denied 1"
      assert text(view, "#policy-rules-view-locked") == "Locked 1"
      assert has_element?(view, "#policy-rules-view-all[aria-current=page]")
      assert text(view, "#policy-rules-pages-footer") == "1–4 of 4"
      refute has_element?(view, "#policy-rules-summary")

      # The Rules tab counts what its All view counts.
      assert has_element?(view, "#policy-tabs a[aria-current=page] .q-tabs-n", "4")

      # A search narrows the views' counts too, as the runs list's do.
      view |> render_hook("rules_search", %{"q" => "github"})
      assert text(view, "#policy-rules-view-all") == "All 2"
      assert text(view, "#policy-rules-view-allowed") == "Allowed 2"
      assert text(view, "#policy-rules-view-denied") == "Denied 0"
      view |> render_hook("rules_search", %{"q" => ""})

      # The section is Network access, and leads to the page of what the runs reached.
      assert has_element?(view, "#policy-hosts-h", "Network access")

      assert has_element?(
               view,
               "#policy-hosts a#policy-hosts-network[href='#{workspace_path(scope, "/network")}']"
             )

      assert has_element?(
               view,
               "[role=region][aria-label='Network access rules of the workspace']"
             )

      assert has_element?(view, "#policy-rules code.q-rule", "/v1/*")
      assert has_element?(view, "#policy-rules .q-every", "every path")
      # The policy names hosts and paths, and no credential.
      refute has_element?(view, "#policy-credentials")
      refute has_element?(view, "#policy-credential")
    end

    test "the view is in the URL, and one the list does not know is every rule", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope, "/policy?view=denied")
      assert has_element?(view, "#policy-rules-view-denied[aria-current=page]")
      assert hosts(view) == ["*.paste.example"]

      view |> element("#policy-rules-view-locked") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?view=locked"))
      assert hosts(view) == ["*.paste.example"]

      view |> element("#policy-rules-view-allowed") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?view=allowed"))
      assert hosts(view) == ["api.example", "github.example", "*.github.example"]

      view = open(conn, scope, "/policy?view=bogus&sort=nope&page=0")
      assert has_element?(view, "#policy-rules-view-all[aria-current=page]")
      assert has_element?(view, "#policy-rules-sort-button[aria-label='Sort: Locked first']")
      assert length(hosts(view)) == 4
    end

    test "the search finds a host, and a qualifier it reads becomes a token", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)

      # As the reader types, the text narrows the list; a qualifier half typed does not.
      view
      |> form("#policy-rules-query", q: "github paths:h")
      |> render_change(%{"_target" => ["q"]})

      assert_patch(view, workspace_path(scope, "/policy?q=github"))
      assert hosts(view) == ["github.example", "*.github.example"]
      assert text(view, "#policy-rules-summary") == "2 rules match Clear"
      refute has_element?(view, "#policy-rules-tokens")

      # On Enter the qualifier is a token, and the text stays.
      view |> form("#policy-rules-query", q: "paths:every github") |> render_submit()
      assert_patch(view, workspace_path(scope, "/policy?q=paths%3Aevery+github"))
      assert has_element?(view, "#policy-rules-token-paths", "every")
      assert has_element?(view, "#policy-rules-query-input[value='github']")
      assert hosts(view) == ["github.example", "*.github.example"]

      view |> form("#policy-rules-query", q: "api") |> render_submit()
      assert_patch(view, workspace_path(scope, "/policy?q=paths%3Aevery+api"))
      assert text(view, "#policy-rules-summary") == "0 rules match"
      refute has_element?(view, "#policy-rules-clear")
      assert text(view, "#policy-rules") =~ "No rule matches."
      assert text(view, "#policy-rules-status[role=status]") =~ "No rule matches."

      # The token's cross takes it away; Clear takes everything away.
      view |> element("#policy-rules-token-paths a") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?q=api"))
      assert hosts(view) == ["api.example"]

      view |> element("#policy-rules-clear") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy"))
      assert length(hosts(view)) == 4

      # A word the list does not read as a qualifier is text.
      view |> form("#policy-rules-query", q: "seen:maybe") |> render_submit()
      assert_patch(view, workspace_path(scope, "/policy?q=seen%3Amaybe"))
      assert hosts(view) == []
    end

    test "the Filter menu writes the same tokens, each counted; Sort is in the URL too", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)
      me = ApiaryWeb.People.short(scope.user.email)

      # Paths, Seen in 14 days and Added by; Source only where there is more than one.
      refute has_element?(view, "#policy-rules-filter-source-0")
      assert text(view, "#policy-rules-filter-paths-0") == "Held to paths 1 rule"
      assert text(view, "#policy-rules-filter-paths-1") == "Every path 3 rules"
      assert text(view, "#policy-rules-filter-seen-1") == "Not seen 4 rules"
      assert text(view, "#policy-rules-filter-by-0") == "#{me} 4 rules"

      view |> element("#policy-rules-filter-paths-0") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?q=paths%3Aheld"))
      assert has_element?(view, "#policy-rules-filter-paths-0[aria-checked=true]")
      assert text(view, "#policy-rules-filter-button") == "Filter 1"
      assert hosts(view) == ["api.example"]
      assert text(view, "#policy-rules-summary") == "1 rule matches"

      # One of a kind: the other value replaces it.
      view |> element("#policy-rules-filter-paths-1") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?q=paths%3Aevery"))
      assert length(hosts(view)) == 3

      view |> element("#policy-rules-filter-seen-0") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?q=paths%3Aevery+seen%3Ayes"))
      assert hosts(view) == []

      view |> element("#policy-rules-filter-by-0") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?q=paths%3Aevery+seen%3Ayes+by%3A#{me}"))

      view = open(conn, scope)
      assert has_element?(view, "#policy-rules-sort-button[aria-label='Sort: Locked first']")
      view |> element("#policy-rules-sort-host") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?sort=host"))

      assert hosts(view) == [
               "api.example",
               "github.example",
               "*.github.example",
               "*.paste.example"
             ]

      assert has_element?(view, "#policy-rules-sort-button[aria-label='Sort: Host']")

      view |> element("#policy-rules-sort-recent") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?sort=recent"))

      assert hosts(view) == [
               "api.example",
               "*.github.example",
               "github.example",
               "*.paste.example"
             ]
    end

    test "pages of 50, and ?rule= opens the page that holds the rule", %{
      conn: conn,
      scope: scope
    } do
      for n <- 1..60 do
        {:ok, _} =
          Policy.allow(scope, nil, %{host: "n#{String.pad_leading("#{n}", 2, "0")}.example"})
      end

      view = open(conn, scope)
      assert text(view, "#policy-rules-view-all") == "All 64"
      assert text(view, "#policy-rules-pages-footer") == "1–50 of 64"
      assert length(hosts(view)) == 50
      assert has_element?(view, "#policy-rules-pages-previous[disabled]")
      assert List.last(hosts(view)) == "n46.example"

      view |> element("#policy-rules-pages-next") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?page=2"))
      assert text(view, "#policy-rules-pages-footer") == "51–64 of 64"
      assert hosts(view) |> hd() == "n47.example"
      assert has_element?(view, "#policy-rules-pages-next[disabled]")

      # A view keeps its own pages; the page is left out of the URL when it is the first.
      view |> element("#policy-rules-view-denied") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy?view=denied"))
      refute has_element?(view, "#policy-rules-pages-next")

      # The rule Network access links to is on the second page: the list opens there.
      view = open(conn, scope, "/policy?rule=n50.example")
      assert has_element?(view, "tr.q-ruled", "n50.example")
      assert text(view, "#policy-rules-pages-footer") == "51–64 of 64"

      # Under a filter that leaves the rule out, the filter gives way to it.
      view = open(conn, scope, "/policy?view=denied&rule=n50.example")
      assert has_element?(view, "tr.q-ruled", "n50.example")
      assert has_element?(view, "#policy-rules-view-all[aria-current=page]")
    end

    test "a change made elsewhere arrives into the filtered list", %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy?view=denied")
      assert hosts(view) == ["*.paste.example"]
      {:ok, _} = Policy.deny(scope, nil, %{host: "late.example"})

      _ = render(view)
      assert hosts(view) == ["*.paste.example", "late.example"]
      assert text(view, "#policy-rules-view-denied") == "Denied 2"
      assert has_element?(view, "#policy-rules-view-denied[aria-current=page]")
    end

    test "an owner locks and unlocks from the row; the toast says what it means",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      id = rule(scope, "github.example").id

      refute has_element?(view, "#rule-#{id}-lock")
      view |> element("#rule-#{id}-menu button", "Lock") |> render_click()

      assert text(view, "#rule-#{id}-lock") == "Locked"
      assert has_element?(view, "#rule-#{id}-menu button", "Unlock")
      lock = "rule-#{id}-lock"
      assert_push_event(view, "policy:focus", %{id: ^lock})

      assert text(view, "#flash-info") =~
               "github.example is locked. No repository can override it."

      assert rule(scope, "github.example").locked
      assert hosts(view) |> Enum.take(2) == ["github.example", "*.paste.example"]

      view |> element("#rule-#{id}-menu button", "Unlock") |> render_click()
      refute rule(scope, "github.example").locked
      refute has_element?(view, "#rule-#{id}-lock")

      # Its lock is gone: the focus goes to the row's menu.
      menu_button = "rule-#{id}-menu-button"
      assert_push_event(view, "policy:focus", %{id: ^menu_button})
    end

    test "a row that leaves the list as it is acted on gives the focus to Add rule",
         %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy?view=locked")
      id = rule(scope, "*.paste.example").id

      view |> element("#rule-#{id}-menu button", "Unlock") |> render_click()
      refute rule(scope, "*.paste.example").locked
      refute has_element?(view, "#rule-#{id}")
      assert_push_event(view, "policy:focus", %{id: "policy-rules-add"})
    end

    test "a lock that puts a target's rule out of force asks first",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      [%{target: target}] = Policy.list_targets(scope)
      {:ok, _} = Policy.deny(scope, target, %{host: "github.example"})

      view = open(conn, scope)
      id = rule(scope, "github.example").id
      view |> element("#rule-#{id}-menu button", "Lock") |> render_click()

      assert has_element?(view, "#rule-#{id}.q-confirming #lock-confirm")
      refute has_element?(view, "dialog#lock-confirm")
      assert text(view, "#lock-confirm") =~ "1 repository rule stops being in force"
      # A target is named by its path, with its system where another system shares the
      # path: here no other system has it. The host in brackets is the rule's.
      assert text(view, "#lock-confirm") =~ ": acme/shop (github.example)"
      refute rule(scope, "github.example").locked

      view |> element("#lock-confirm-button") |> render_click()
      assert rule(scope, "github.example").locked
    end

    test "a lock's question names a target whose path another system has with its system",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      started_run(scope, shop("gitlab.example"))

      for %{target: target} <- Policy.list_targets(scope),
          do: {:ok, _} = Policy.deny(scope, target, %{host: "github.example"})

      view = open(conn, scope)
      id = rule(scope, "github.example").id
      view |> element("#rule-#{id}-menu button", "Lock") |> render_click()

      assert text(view, "#lock-confirm") =~ "2 repository rules stop being in force"

      assert text(view, "#lock-confirm") =~
               ": github.example/acme/shop (github.example) ; gitlab.example/acme/shop (github.example)"
    end

    test "removing a plain rule is immediate; a locked one asks", %{conn: conn, scope: scope} do
      view = open(conn, scope)

      view
      |> element("#rule-#{rule(scope, "api.example").id}-menu button", "Remove")
      |> render_click()

      refute rule(scope, "api.example")
      assert text(view, "#flash-info") =~ "The rule api.example is removed."

      # The focus goes to the next row's menu.
      next = "rule-#{rule(scope, "github.example").id}-menu-button"
      assert_push_event(view, "policy:focus", %{id: ^next})

      locked = rule(scope, "*.paste.example")
      view |> element("#rule-#{locked.id}-menu button", "Remove") |> render_click()

      # The rule's row asks in place, not a dialog; Cancel gives the row back.
      assert has_element?(view, "#rule-#{locked.id}.q-confirming #remove-confirm")
      refute has_element?(view, "dialog#remove-confirm")
      assert text(view, "#remove-confirm") =~ "Remove the deny rule *.paste.example?"
      assert text(view, "#remove-confirm") =~ "This rule is locked"
      assert rule(scope, "*.paste.example")

      view |> element("#remove-confirm-cancel") |> render_click()
      refute has_element?(view, "#remove-confirm")
      assert has_element?(view, "#rule-#{locked.id}-menu")
      menu_button = "rule-#{locked.id}-menu-button"
      assert_push_event(view, "policy:focus", %{id: ^menu_button})

      view |> element("#rule-#{locked.id}-menu button", "Remove") |> render_click()

      view |> element("#remove-confirm-button") |> render_click()
      refute rule(scope, "*.paste.example")
    end

    test "removing the last row the list shows gives the focus to Add rule",
         %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy?q=api")
      assert hosts(view) == ["api.example"]

      view
      |> element("#rule-#{rule(scope, "api.example").id}-menu button", "Remove")
      |> render_click()

      refute rule(scope, "api.example")
      assert_push_event(view, "policy:focus", %{id: "policy-rules-add"})
    end

    @tag needs: :path_rules
    test "Edit opens the rule's page, its paths in the field", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      id = rule(scope, "api.example").id

      view |> element("#rule-#{id}-menu a", "Edit") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/rules/#{id}/edit"))
      assert text(view, "#policy-rule-host-shown") == "api.example"
      assert has_element?(view, "#policy-rule-paths[value='/v1/*']")

      # The event the row's Edit paths sent before is still answered, with the page.
      view |> element("#policy-rule-save-cancel") |> render_click()
      render_click(view, "edit_paths", %{"id" => id})
      assert_patch(view, workspace_path(scope, "/policy/rules/#{id}/edit"))
    end

    test "the old Edit paths event leads only an id in a rule id's form to Edit rule",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)

      # A crafted id leads nowhere, and the page stays up.
      for bad <- [
            %{},
            %{"id" => %{}},
            %{"id" => 7},
            %{"id" => String.duplicate("a", 65)},
            %{"id" => "a/b"},
            %{"id" => "../x"},
            %{"id" => "x?y=1"}
          ] do
        render_click(view, "edit_paths", bad)
        refute_patched(view)
        assert has_element?(view, "#policy-rules")
      end

      id = rule(scope, "api.example").id
      render_click(view, "edit_paths", %{"id" => id})
      assert_patch(view, workspace_path(scope, "/policy/rules/#{id}/edit"))
    end

    test "the menu changes a rule's action, and the toast names the version",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      id = rule(scope, "api.example").id

      assert has_element?(view, "#rule-#{id}-menu button", "Change to deny")
      refute has_element?(view, "#rule-#{id}-menu button", "Change to allow")

      view |> element("#rule-#{id}-menu button", "Change to deny") |> render_click()

      assert rule(scope, "api.example").action == "deny"

      # The rule is written anew: the focus goes to its row's menu, found by its host.
      menu_button = "rule-#{rule(scope, "api.example").id}-menu-button"
      assert_push_event(view, "policy:focus", %{id: ^menu_button})
      assert text(view, "#flash-info") =~ "api.example is denied for the workspace. Version"

      id = rule(scope, "api.example").id
      assert has_element?(view, "#rule-#{id}-menu button", "Change to allow")

      view |> element("#rule-#{id}-menu button", "Change to allow") |> render_click()

      assert rule(scope, "api.example").action == "allow"
      assert text(view, "#flash-info") =~ "api.example is allowed for the workspace. Version"
    end

    test "a change made elsewhere arrives without a reload", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      {:ok, _} = Policy.allow(scope, nil, %{host: "late.example"})

      # The broadcast is in the view's mailbox; once it is handled, the reload is next.
      _ = render(view)
      assert has_element?(view, "#policy-rules .q-host", "late.example")
    end
  end

  describe "a member" do
    setup %{scope: scope} do
      {:ok, _} = Policy.deny(scope, nil, %{host: "*.paste.example", locked: true})
      {:ok, _} = Policy.allow(scope, nil, %{host: "github.example"})
      :ok
    end

    test "reads locks and the mode, and changes neither", %{scope: scope} = context do
      view = open(as_member(context), scope)
      locked = rule(scope, "*.paste.example")
      plain = rule(scope, "github.example")

      assert text(view, "#rule-#{locked.id}-lock") == "Locked"
      assert has_element?(view, "span#rule-#{locked.id}-lock[tabindex='0']")
      refute has_element?(view, "#rule-#{locked.id}-menu")
      refute has_element?(view, "#rule-#{plain.id}-lock")
      assert has_element?(view, "#rule-#{plain.id}-menu")
      refute has_element?(view, "#rule-#{plain.id}-menu button", "Lock")

      # The card as an owner sees it, with nothing to change and no control drawn off.
      assert text(view, "#policy-mode-value") == "Observe"
      refute has_element?(view, "#policy-mode-change")
      refute has_element?(view, "#policy-mode [aria-disabled]")
      assert text(view, "#policy-mode-owners") == "Only an owner or an admin sets a mode."
    end

    test "edits what is not locked", %{scope: scope} = context do
      view = open(as_member(context), scope)

      type(view, %{host: "api.example"})
      add(view)
      assert rule(scope, "api.example")
    end

    test "is told who may change a locked rule: the core's words, or an edition's sentence after what is locked",
         %{scope: scope} = context do
      {:ok, _} = Policy.lock(scope, rule(scope, "github.example"))
      conn = as_member(context)
      unknown = "#rule-#{rule(scope, "*.paste.example").id}-lock"
      known = "#rule-#{rule(scope, "github.example").id}-lock"
      by = Regex.escape("Locked by #{scope.user.email} on ")

      view = open(conn, scope)

      assert attribute(view, unknown, "data-tip") ==
               "Locked. Only an owner can change or unlock it."

      assert attribute(view, known, "data-tip") =~
               ~r/\A#{by}[^.]+\. Only an owner can change or unlock it\.\z/

      type(view, %{host: "*.paste.example"})

      assert text(view, "#policy-rule-refusal") ==
               "Only an owner can lock, unlock or change a locked rule."

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.LockWorded)
      sentence = Apiary.EditionStubs.LockWorded.sentence()
      view = open(conn, scope)
      assert attribute(view, unknown, "data-tip") == "Locked. #{sentence}"

      assert attribute(view, known, "data-tip") =~
               ~r/\A#{by}[^.]+\. #{Regex.escape(sentence)}\z/

      type(view, %{host: "*.paste.example"})
      assert text(view, "#policy-rule-refusal") == sentence
    end

    test "is refused on the New rule page on a locked rule", %{scope: scope} = context do
      view = open(as_member(context), scope)

      type(view, %{host: "*.paste.example"})

      assert text(view, "#policy-rule-refusal") =~
               "Only an owner can lock, unlock or change a locked rule."

      add(view)
      assert rule(scope, "*.paste.example").action == "deny"
    end

    test "a crafted event gets the refusal, and nothing changes", %{scope: scope} = context do
      view = open(as_member(context), scope)

      render_hook(view, "mode_open", %{})
      refute has_element?(view, "#policy-mode-form")
      assert text(view, "#policy-write-error") == "Only an owner or an admin sets a mode."
      render_hook(view, "mode_pick", %{"mode" => "enforce"})
      render_hook(view, "mode_set", %{"mode" => "enforce"})
      refute has_element?(view, "#policy-mode-form")
      assert Policy.get_mode(scope) == "observe"

      render_hook(view, "lock_toggle", %{"id" => rule(scope, "github.example").id})
      refute rule(scope, "github.example").locked
      assert text(view, "#policy-write-error") =~ "Only an owner"

      render_hook(view, "remove", %{"id" => rule(scope, "*.paste.example").id})
      assert rule(scope, "*.paste.example")
    end
  end

  describe "the mode" do
    setup %{scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      :ok
    end

    test "the card is above the tabs on every tab, and not on a version or its export", %{
      conn: conn,
      scope: scope
    } do
      for rest <- ~w(/policy /policy/targets /policy/history /policy/document) do
        view = open(conn, scope, rest)
        [header, card, tabs] = order(view, ~w(policy-header policy-mode policy-tabs))
        assert header < card and card < tabs, rest
      end

      # A version opened from the history and the export state their own mode: no card,
      # the version in force as well as an older one.
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})

      for rest <- ~w(/policy/versions/1 /policy/versions/2 /policy/versions/2/export) do
        view = open(conn, scope, rest)
        refute has_element?(view, "#policy-mode"), rest
      end
    end

    test "the Document tab shows the document in force under the card, and a mode change in place",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      view |> element("#policy-tabs-document") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/document"))

      # The page's own header, the card and the tabs, then the version in force.
      [header, card, tabs, version] =
        order(view, ~w(policy-header policy-mode policy-tabs policy-version-h))

      assert header < card and card < tabs and tabs < version
      assert has_element?(view, "#policy-tabs-document[aria-current=page]")
      assert has_element?(view, "h1", "Policy")
      assert has_element?(view, "h2#policy-version-h", "Version 2")
      assert text(view, "#policy-page") =~ "In force"
      assert text(view, "#version-strip") =~ "Mode observe"
      assert text(view, "#policy-mode-value") == "Observe"
      assert page_title(view) =~ "Version 2 · Policy"

      # The document's bar holds Copy, the tab's one place for it; no Export on this tab.
      assert has_element?(
               view,
               "#version-doc .q-docwell-bar button#version-copy[aria-label=Copy][data-copy]"
             )

      refute has_element?(view, "#version-export")
      refute has_element?(view, "#policy-export-button")

      # Its views stay on the tab.
      view |> element("#version-view button", "Document") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/document?view=document"))
      assert text(view, "#version-pretty") =~ ~s("mode" : "observe")

      # Enforce, saved from the card: the new version, its number and its mode, in place.
      pick_mode(view, "enforce")
      set_mode(view)
      assert Policy.get_mode(scope) == "enforce"

      assert has_element?(view, "#policy-mode")
      assert text(view, "#policy-mode-value") == "Enforce"
      assert has_element?(view, "#policy-tabs-document[aria-current=page]")
      assert has_element?(view, "h2#policy-version-h", "Version 3")
      assert text(view, "#version-strip") =~ "Mode enforce"
      assert text(view, "#version-pretty") =~ ~s("mode" : "enforce")
      assert has_element?(view, "#ver-3[aria-current=page]")
      assert page_title(view) =~ "Version 3 · Policy"

      # And back to observe, from elsewhere: the page follows the change too.
      {:ok, _} = Policy.set_mode(scope, "observe")
      _ = render(view)

      assert text(view, "#policy-mode-value") == "Observe"
      assert has_element?(view, "h2#policy-version-h", "Version 4")
      assert text(view, "#version-strip") =~ "Mode observe"
      assert text(view, "#version-pretty") =~ ~s("mode" : "observe")
    end

    test "Change mode opens the choices in place: native radios, the current one checked",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      view |> element("#policy-mode-change") |> render_click()

      assert_push_event(view, "policy:focus", %{id: "policy-mode-opt-observe"})
      refute has_element?(view, "#policy-mode-change")
      refute has_element?(view, "#policy-page dialog")

      assert has_element?(
               view,
               "#policy-mode form#policy-mode-form fieldset legend#policy-mode-legend"
             )

      assert text(view, "#policy-mode-legend") == "Choose the workspace's default mode"
      assert has_element?(view, "input#policy-mode-opt-observe[type=radio][name=mode][checked]")
      assert has_element?(view, "input#policy-mode-opt-enforce[type=radio][name=mode]")
      refute has_element?(view, "input#policy-mode-opt-enforce[checked]")
      refute has_element?(view, "#policy-mode [role=radio]")
      assert text(view, "#policy-mode-current") == "Current"
      assert has_element?(view, "#policy-mode-opt-observe-h #policy-mode-current")

      assert text(view, "#policy-mode-opt-enforce-p") == "A connection no rule allows is denied."

      # The pick is the mode now: nothing is asked, and only Cancel is offered.
      assert text(view, "#policy-mode-now") == "Observe is the mode now."
      refute has_element?(view, "#policy-mode-q")
      refute has_element?(view, "#policy-mode-set")
      assert has_element?(view, "#policy-mode-cancel")
    end

    test "a pick only selects; the question follows the pick, and nothing saves until its button",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)

      pick_mode(view, "enforce")
      assert Policy.get_mode(scope) == "observe"
      assert text(view, "#policy-mode-value") == "Observe"
      assert has_element?(view, "input#policy-mode-opt-enforce[checked]")
      assert text(view, "#policy-mode-q") == "Set the workspace's default to enforce?"
      assert text(view, "#policy-mode-set") =~ "Set the default to enforce"
      assert has_element?(view, "#policy-mode-set.btn-primary[type=submit]")
      refute has_element?(view, "#flash-info")

      # Back to the mode now: the question goes, nothing was saved.
      pick_mode(view, "observe")
      refute has_element?(view, "#policy-mode-q")
      refute has_element?(view, "#mode-would")
      assert text(view, "#policy-mode-now") == "Observe is the mode now."
      assert Policy.get_mode(scope) == "observe"

      view |> element("#policy-mode-cancel") |> render_click()
      refute has_element?(view, "#policy-mode-form")
      assert_push_event(view, "policy:focus", %{id: "policy-mode-change"})
      assert Policy.get_mode(scope) == "observe"
    end

    test "what enforce would deny names a tool invocation by its tool", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop(), egress: [tool_invocation_data(%{"rule" => ""})])

      view = open(conn, scope)
      pick_mode(view, "enforce")

      assert has_element?(view, "#mode-would .q-dest-tool .q-tool-name", "files")
      assert text(view, "#mode-would .q-dest-tool") =~ "files.tools.internal"
    end

    test "what enforce would deny cleans and isolates each host, a tool's too, so nothing is reordered",
         %{conn: conn, scope: scope} do
      host = "evil\u202Elpmaxe.<script>"

      started_run(scope, shop(),
        egress: [
          %{"host" => host, "decision" => "allowed", "rule" => ""},
          tool_invocation_data(%{"host" => "tool." <> host, "rule" => ""})
        ]
      )

      view = open(conn, scope)
      pick_mode(view, "enforce")

      # The override is dropped (`Apiary.ExternalText.sent/1`), the rest isolated.
      shown = "evillpmaxe.<script>"
      assert has_element?(view, "#mode-would .q-dest:not(.q-dest-tool) > bdi", shown)
      assert has_element?(view, "#mode-would .q-dest-tool .text-faint > bdi", "tool." <> shown)
      assert render(view) =~ ~r{<bdi[^>]*>evillpmaxe.&lt;script&gt;</bdi>}
      refute view |> element("#mode-would") |> render() =~ "\u202E"
    end

    test "the fact line says no run reached out only when none did", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)
      assert text(view, "#policy-mode-fact") == "No run has reached out in the last 14 days."

      # A runtime's host: allowed for every run, so nothing is uncovered, but a run reached out.
      started_run(scope, shop(),
        egress: [%{"host" => "api.anthropic.com", "decision" => "allowed", "rule" => ""}]
      )

      view = open(conn, scope)

      assert text(view, "#policy-mode-fact") ==
               "Every destination that runs reached in the last 14 days is covered by a rule or allowed for every run."
    end

    test "the fact line says nothing for the runs of a target that overrides the workspace's mode",
         %{
           conn: conn,
           scope: scope
         } do
      run =
        started_run(scope, shop(),
          egress: [
            %{"host" => "api.anthropic.com", "decision" => "allowed", "rule" => ""},
            %{"host" => "tracker.example", "decision" => "denied", "rule" => ""}
          ]
        )

      target = Apiary.Repo.get!(Apiary.Runs.Target, run.target_id)
      {:ok, _} = Policy.set_mode(scope, target, "enforce")

      view = open(conn, scope)
      refute has_element?(view, "#policy-mode-fact")
    end

    test "the fact line says nothing for a host denied with no rule before observe", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.set_mode(scope, "enforce")

      started_run(scope, shop(),
        egress: [
          %{"host" => "api.anthropic.com", "decision" => "allowed", "rule" => ""},
          %{"host" => "tracker.example", "decision" => "denied", "rule" => ""}
        ]
      )

      {:ok, _} = Policy.set_mode(scope, "observe")

      view = open(conn, scope)
      refute has_element?(view, "#policy-mode-fact")
    end

    test "under enforce the fact line says no run reached out only when none did", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.set_mode(scope, "enforce")
      view = open(conn, scope)
      assert text(view, "#policy-mode-fact") == "No run has reached out in the last 14 days."

      started_run(scope, shop(),
        egress: [%{"host" => "api.anthropic.com", "decision" => "allowed", "rule" => ""}]
      )

      view = open(conn, scope)

      assert text(view, "#policy-mode-fact") ==
               "No host that runs reached in the last 14 days was denied."
    end

    test "the fact line and what enforce would deny leave out the run API", %{
      conn: conn,
      scope: scope
    } do
      run_api = %{
        "host" => RunApi.placeholder(),
        "port" => 80,
        "decision" => "allowed",
        "rule" => RunApi.rule()
      }

      started_run(scope, shop(),
        egress: [
          run_api,
          run_api,
          %{"host" => "files.cdn.example", "decision" => "allowed", "rule" => ""}
        ]
      )

      view = open(conn, scope)
      assert text(view, "#policy-mode-fact") =~ "1 attempt to 1 host had no rule"

      pick_mode(view, "enforce")
      assert text(view, "#mode-would-n") == "1 destination"
      assert text(view, "#mode-would") =~ "files.cdn.example"
      refute text(view, "#mode-would") =~ RunApi.placeholder()
    end

    test "the observe line counts hosts: a host's paths are one", %{conn: conn, scope: scope} do
      cdn = %{"host" => "files.cdn.example", "decision" => "allowed", "rule" => ""}

      started_run(scope, shop(),
        egress: [Map.put(cdn, "path", "/a.png"), Map.put(cdn, "path", "/b.png")]
      )

      view = open(conn, scope)
      assert text(view, "#policy-mode-fact") =~ "2 attempts to 1 host had no rule"
    end

    test "going to enforce asks, lists what would be denied, and allows from the list",
         %{conn: conn, scope: scope} do
      started_run(scope, shop(),
        egress: [%{"host" => "files.cdn.example", "decision" => "allowed", "rule" => ""}]
      )

      view = open(conn, scope)
      assert text(view, "#policy-mode-fact") =~ "1 attempt to 1 host had no rule"

      pick_mode(view, "enforce")
      assert Policy.get_mode(scope) == "observe"
      assert text(view, "#policy-mode-q") =~ "Set the workspace's default to enforce"
      assert text(view, "#policy-mode-q-effect") =~ "a connection no rule allows is denied"

      assert text(view, "#policy-mode-q-effect") =~
               "in the 1 repository that follows the workspace's default"

      assert text(view, "#mode-would") =~ "files.cdn.example"
      assert text(view, "#mode-would-n") == "1 destination"

      view
      |> element("#mode-would button", "Allow for the workspace: files.cdn.example")
      |> render_click()

      assert rule(scope, "files.cdn.example")
      assert text(view, "#mode-would-n") == "none left"
      assert_push_event(view, "policy:focus", %{id: "policy-mode-set"})
      assert has_element?(view, "input#policy-mode-opt-enforce[checked]")

      set_mode(view)
      assert Policy.get_mode(scope) == "enforce"
      refute has_element?(view, "#policy-mode-form")
      assert text(view, "#policy-mode-value") == "Enforce"
      assert_push_event(view, "policy:focus", %{id: "policy-mode-change"})

      assert text(view, "#flash-info") =~
               "The workspace's default is enforce. 1 repository follows it. Version"

      assert text(view, "#policy-announce") =~ "The workspace's default is enforce."
      assert text(view, "#nav-policy-mode") == "enforce"
    end

    test "a destination no rule can allow is listed with no Allow, and still counted",
         %{conn: conn, scope: scope} do
      started_run(scope, shop(), egress: unchangeable_egress())

      view = open(conn, scope)
      pick_mode(view, "enforce")

      # Enforce denies each of them: all five are counted.
      assert text(view, "#mode-would-n") == "5 destinations"

      for host <- unchangeable_hosts() do
        key = Common.would_key(%{host: host, path: nil})
        assert has_element?(view, "#would-#{key}", host)
        refute has_element?(view, "#would-#{key}-allow")
        refute has_element?(view, "#would-#{key} button")

        # Asked anyway, nothing is written and nothing is refused.
        render_hook(view, "would_allow", %{"key" => key})
        refute has_element?(view, "p.text-error-soft-content[role=alert]")
      end

      assert Policy.list_rules(scope, nil) |> Enum.map(& &1.host) == ["registry.example"]

      # The one a rule can allow keeps its Allow; after it, no Allow is open, so the focus
      # goes to the button that saves the pick.
      view
      |> element("#mode-would button", "Allow for the workspace: flags.example")
      |> render_click()

      assert rule(scope, "flags.example")
      assert text(view, "#mode-would-n") == "4 destinations"
      assert_push_event(view, "policy:focus", %{id: "policy-mode-set"})
    end

    test "a host longer than 255 bytes is listed cut and marked, as its connection keeps it, with no Allow",
         %{conn: conn, scope: scope} do
      long = String.duplicate("a", 292) <> ".example"
      assert byte_size(long) == 300
      cut = String.duplicate("a", 252) <> "…"

      started_run(scope, shop(),
        egress: [
          %{"host" => long, "decision" => "allowed", "rule" => ""},
          %{"host" => "flags.example", "decision" => "allowed", "rule" => ""}
        ]
      )

      view = open(conn, scope)
      pick_mode(view, "enforce")

      # Enforce denies both: both are counted.
      assert text(view, "#mode-would-n") == "2 destinations"

      key = Common.would_key(%{host: cut, path: nil})
      assert text(view, "#would-#{key}") =~ cut
      refute text(view, "#would-#{key}") =~ String.duplicate("a", 253)
      refute has_element?(view, "#would-#{key}-allow")
      refute has_element?(view, "#would-#{key} button")

      # Asked anyway, nothing is written and nothing is refused.
      render_hook(view, "would_allow", %{"key" => key})
      refute has_element?(view, "p.text-error-soft-content[role=alert]")
      assert Policy.list_rules(scope, nil) |> Enum.map(& &1.host) == ["registry.example"]

      assert has_element?(view, "#mode-would button", "Allow for the workspace: flags.example")
    end

    test "each Allow names its destination, and the focus goes on to the next one open",
         %{conn: conn, scope: scope} do
      started_run(scope, shop(),
        egress: [
          %{"host" => "files.cdn.example", "decision" => "allowed", "rule" => ""},
          %{"host" => "mirror.example", "decision" => "allowed", "rule" => ""},
          %{"host" => "mirror.example", "decision" => "allowed", "rule" => ""},
          %{"host" => "assets.example", "decision" => "allowed", "rule" => ""},
          %{"host" => "assets.example", "decision" => "allowed", "rule" => ""},
          %{"host" => "assets.example", "decision" => "allowed", "rule" => ""}
        ]
      )

      view = open(conn, scope)
      pick_mode(view, "enforce")

      # Most attempts first: assets.example, mirror.example, files.cdn.example.
      allow = fn host ->
        "would-#{Common.would_key(%{host: host, path: nil})}-allow"
      end

      # Each reads "Allow for the workspace"; its name goes on with the destination.
      for host <- ~w(assets.example mirror.example files.cdn.example) do
        assert name(view, "button##{allow.(host)}") == "Allow for the workspace: #{host}"
        assert text(view, "button##{allow.(host)} .sr-only") == ": #{host}"
      end

      # The one acted on goes; the focus goes to the next Allow still open, then from the
      # top, and with none left to the button that saves the pick.
      view |> element("##{allow.("mirror.example")}") |> render_click()
      next = allow.("files.cdn.example")
      assert_push_event(view, "policy:focus", %{id: ^next})
      refute has_element?(view, "##{allow.("mirror.example")}")

      view |> element("##{next}") |> render_click()
      first = allow.("assets.example")
      assert_push_event(view, "policy:focus", %{id: ^first})

      view |> element("##{first}") |> render_click()
      assert_push_event(view, "policy:focus", %{id: "policy-mode-set"})
      assert text(view, "#mode-would-n") == "none left"
      assert Policy.get_mode(scope) == "observe"
    end

    test "with nothing to deny the list gives way to a sentence; Escape changes nothing",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      pick_mode(view, "enforce")
      assert text(view, "#mode-would-none") =~ "Every destination your runs reached"

      # The question is in the card, under the options, not a dialog; what it does is read
      # with it and with its button.
      assert has_element?(view, "#policy-mode-form #policy-mode-q")
      refute has_element?(view, "#policy-page dialog")

      assert has_element?(
               view,
               "[role=group][aria-labelledby=policy-mode-q][aria-describedby=policy-mode-q-effect]"
             )

      assert has_element?(view, "#policy-mode-set[aria-describedby=policy-mode-q-effect]")

      # Escape is the PolicyPage hook's, with the focus in the choices: an Escape for the
      # palette or a search leaves them open. The hook sends mode_cancel.
      refute has_element?(view, "#policy-mode-form[phx-window-keydown]")
      render_hook(view, "mode_cancel", %{})
      refute has_element?(view, "#policy-mode-form")
      assert_push_event(view, "policy:focus", %{id: "policy-mode-change"})
      assert Policy.get_mode(scope) == "observe"

      # The list of keys `?` shows is a panel in the page, hidden until asked, not a dialog;
      # the modes are native radios, and it has no line for them.
      assert has_element?(view, "#policy-page section#policy-keys[hidden]", "This list")
      refute render(view) =~ "Space asks to switch"
      refute has_element?(view, "dialog#policy-keys")

      # The choices stay open on another tab, the card being above the tabs.
      pick_mode(view, "enforce")
      view |> element("#policy-tabs a", "History") |> render_click()
      assert has_element?(view, "input#policy-mode-opt-enforce[checked]")
      assert has_element?(view, "#policy-mode-q")
      view |> element("#policy-tabs a", "Rules") |> render_click()
      assert has_element?(view, "#policy-mode-q")
      assert Policy.get_mode(scope) == "observe"
    end

    test "going back to observe asks too, says a deny still holds, and is never red", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.set_mode(scope, "enforce")
      view = open(conn, scope)
      assert text(view, "#policy-mode-value") == "Enforce"

      pick_mode(view, "observe")
      assert text(view, "#policy-mode-q") == "Set the workspace's default to observe?"

      assert text(view, "#policy-mode-q-effect") =~
               "only what a deny rule names is denied in the runs that name no repository"

      assert text(view, "#policy-mode-q-effect") =~
               "The rules stay as they are, locked ones too: a deny holds in either mode."

      assert has_element?(view, "#policy-mode-set.btn-primary", "Set the default to observe")
      refute has_element?(view, "#policy-mode .btn-error")

      set_mode(view)
      assert Policy.get_mode(scope) == "observe"
      assert text(view, "#policy-mode-value") == "Observe"
      assert text(view, "#flash-info") =~ "The workspace's default is observe."
    end

    test "submitting the mode now saves nothing and closes the choices", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)
      view |> element("#policy-mode-change") |> render_click()
      render_hook(view, "mode_set", %{})
      refute has_element?(view, "#policy-mode-form")
      assert_push_event(view, "policy:focus", %{id: "policy-mode-change"})
      refute has_element?(view, "#flash-info")
      assert Policy.list_changes(scope, nil, 1).total == 2
    end
  end

  describe "targets that set their own mode" do
    setup %{scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      started_run(scope, shop())
      started_run(scope, %{"forge" => "github.example", "repository" => "acme/docs"})

      docs =
        Enum.find(Policy.list_targets(scope), &(&1.target.path == "acme/docs")).target

      {:ok, _} = Policy.set_mode(scope, docs, "enforce")
      %{docs: docs}
    end

    test "the workspace's page says how many, and the sidebar tag counts them", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)

      assert text(view, "#policy-mode-effect") =~
               "Followed by 1 of 2 repositories; 1 overrides it with enforce"

      assert has_element?(
               view,
               "#policy-mode-effect a[href='#{workspace_path(scope, "/policy/targets?mode=own")}']"
             )

      assert text(view, "#nav-policy-mode") == "observe"

      assert has_element?(
               view,
               "#nav-policy-mode[title=\"The workspace's default mode is observe. 1 repository overrides it with enforce.\"]"
             )
    end

    test "a managed workspace with a mode set and no rule says what version is served",
         %{scope: scope} do
      other = scope_fixture()
      {:ok, _} = Policy.set_mode(other, "enforce")
      %{user: owner} = %{user: other.user}
      view = open(log_in_user(build_conn(), owner), other)
      assert text(view, "#policy-first-version") =~ "Version 2 is what machines are served now"
      _ = scope
    end

    test "the confirm names those that do not change", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      pick_mode(view, "enforce")

      assert text(view, "#policy-mode-q-effect") =~
               "1 repository overrides the mode and does not change."
    end

    test "the targets list names a target's system and path cleaned, in its row and its title",
         %{conn: conn, scope: scope} do
      path = "acme/\u202Ewiki\u200B"
      started_run(scope, %{"forge" => "git\u202E.example", "repository" => path})
      started_run(scope, %{"forge" => "lab.example", "repository" => path})

      view = open(conn, scope, "/policy/targets")
      list = view |> element("#policy-targets") |> render()
      assert list =~ ~s(title="git.example/acme/wiki")

      assert list =~
               ~r{<bdi[^>]*>git.example</bdi>/</span><span[^>]*class="q-target-path"><bdi[^>]*>acme/wiki</bdi>}

      refute list |> String.replace(~r/ (id|href)="[^"]*"/, "") =~ ~r/[\x{202E}\x{200B}]/u
    end

    test "the targets list has a Mode column, and ?mode=own keeps those with their own",
         %{conn: conn, docs: docs, scope: scope} do
      view = open(conn, scope, "/policy/targets")
      assert text(view, "#targets-summary") =~ "1 overrides the mode"
      assert text(view, "#target-#{docs.id} .q-c-mode") == "enforce overridden"
      assert text(view, "#policy-targets") =~ "observe Follows the workspace"

      view = open(conn, scope, "/policy/targets?mode=own")
      assert has_element?(view, "#target-#{docs.id}")

      assert view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query(".q-target-row")
             |> Enum.count() == 1

      assert text(view, "#targets-own-only") =~ "Showing those that override the mode."
    end
  end

  describe "targets" do
    test "none has posted", %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy/targets")
      assert has_element?(view, "h2", "No repositories yet")
    end

    test "one row per target, with what it has of its own", %{conn: conn, scope: scope} do
      started_run(scope, shop())
      started_run(scope, %{"forge" => "github.example", "repository" => "acme/docs"})

      target =
        Enum.find(Policy.list_targets(scope), &(&1.target.path == "acme/shop")).target

      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      {:ok, _} = Policy.deny(scope, target, %{host: "registry.example"})

      view = open(conn, scope, "/policy/targets")

      assert text(view, "#targets-summary") =~ "2 repositories have posted runs"
      assert text(view, "#targets-summary") =~ "1 with repository rules"
      assert text(view, "#target-#{target.id}") =~ "Repository rules"
      assert text(view, "#target-#{target.id}") =~ "v1"
      # Whose version each row shows, and no bare 0 where nothing is to review.
      refute text(view, "#target-#{target.id} .q-c-version") =~ "baseline"
      assert text(view, "#policy-targets") =~ "v2 of the workspace's policy"

      refute view |> element("#target-#{target.id} td.q-num:nth-of-type(6)") |> render() =~
               ">0<"

      assert text(view, "#policy-targets") =~ "Follows the workspace"

      # The repository's name is cut to its column, whole in its title.
      assert has_element?(view, "#target-#{target.id} a.q-target-name.q-cut[title$='/acme/shop']")

      assert has_element?(
               view,
               "#target-#{target.id} a[href='#{workspace_path(scope, "/targets/#{target.public_id}/policy")}']"
             )

      assert has_element?(
               view,
               "#target-#{target.id} a[href='#{workspace_path(scope, "/targets/#{target.public_id}/policy/versions/1")}']"
             )
    end

    test "a target whose path another system has is linked by its id, named with its system",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      started_run(scope, shop("gitlab.example"))

      target =
        Enum.find(Policy.list_targets(scope), &(&1.target.system == "gitlab.example")).target

      {:ok, _} = Policy.deny(scope, target, %{host: "registry.example"})

      view = open(conn, scope, "/policy/targets")
      base = workspace_path(scope, "/targets/#{target.public_id}/policy")

      assert has_element?(
               view,
               "#target-#{target.id} a[href='#{base}']",
               "gitlab.example/acme/shop"
             )

      assert has_element?(view, "#target-#{target.id} a[href='#{base}/versions/1']")
    end
  end

  describe "a person whose account is deleted" do
    test "is a former member beside their rule and in the history",
         %{conn: conn, scope: scope} do
      %{scope: member, user: user} = member_fixture(scope, :member)
      {:ok, rule} = Policy.allow(member, nil, %{host: "registry.example"})
      {:ok, _} = Apiary.Accounts.delete_user(member)

      view = open(conn, scope)
      assert text(view, "#rule-#{rule.id} .q-pr-by") =~ "Former member"
      refute has_element?(view, "#policy-rules-filter-by-0")

      view = open(conn, scope, "/policy/history")
      assert text(view, "#history-list") =~ "Former member allowed registry.example"
      refute render(view) =~ user.email
    end

    test "is a former member in the rule form's words of their rule",
         %{conn: conn, scope: scope} do
      %{scope: member} = member_fixture(scope, :member)
      {:ok, _} = Policy.allow(member, nil, %{host: "registry.example"})
      {:ok, _} = Apiary.Accounts.delete_user(member)

      view = open(conn, scope)
      type(view, %{host: "registry.example"})

      assert text(view, "#policy-rule-host-error") =~
               "registry.example is already allowed for the workspace, by Former member on"
    end
  end

  describe "a person who is not a member of the organisation" do
    test "is named beside their rule and in the rule form's words, as the history names them",
         %{conn: conn, scope: scope} do
      %{scope: member, user: user, membership: membership} = member_fixture(scope, :member)
      {:ok, rule} = Policy.allow(member, nil, %{host: "registry.example"})
      {:ok, _} = Apiary.Organisations.remove_member(scope, membership.id)
      local = user.email |> String.split("@") |> hd()

      view = open(conn, scope)
      assert text(view, "#rule-#{rule.id} .q-pr-by") =~ local
      refute text(view, "#rule-#{rule.id} .q-pr-by") =~ "Former member"

      type(view, %{host: "registry.example"})

      assert text(view, "#policy-rule-host-error") =~
               "registry.example is already allowed for the workspace, by #{local} on"

      view = open(conn, scope, "/policy/history")

      assert text(view, "#history-list") =~
               "#{String.upcase(String.first(user.email))} #{user.email} allowed registry.example"

      assert has_element?(view, ~s{#history-list summary abbr[data-tip="#{user.email}"]})
      refute has_element?(view, "#history-list summary abbr[tabindex]")
    end
  end

  describe "who made a rule, not a member of the organisation at all" do
    test "is named beside the rule by their account", %{conn: conn, scope: scope} do
      user = Apiary.AccountsFixtures.user_fixture()
      {:ok, rule} = Policy.allow(scope, nil, %{host: "registry.example"})
      rule |> Ecto.Changeset.change(created_by_id: user.id) |> Apiary.Repo.update!()

      view = open(conn, scope)

      assert text(view, "#rule-#{rule.id} .q-pr-by") =~
               Apiary.Accounts.User.short_name(user.email)

      refute text(view, "#rule-#{rule.id} .q-pr-by") =~ "Former member"
    end
  end

  describe "who made a version" do
    # The version page of the workspace's version that `member` made by allowing a host,
    # once `change` ran on that version: its strip's text and its line in Versions.
    defp version_of(conn, scope, member, change) do
      {:ok, _rule} = Policy.allow(member, nil, %{host: "registry.example"})
      %{items: [latest | _]} = Policy.list_configurations(scope, nil, 1)
      assert latest.changed_by_id == member.user.id
      change.(latest)

      view = open(conn, scope, "/policy/versions/#{latest.version}")
      {text(view, "#version-strip"), text(view, "#ver-#{latest.version}")}
    end

    test "a person removed from the organisation is named by their account",
         %{conn: conn, scope: scope} do
      member = member_fixture(scope, :member)

      {strip, line} =
        version_of(conn, scope, member.scope, fn _version ->
          {:ok, _} = Apiary.Organisations.remove_member(scope, member.membership.id)
        end)

      letter = "#{String.upcase(String.first(member.user.email))} #{member.user.email}"
      assert strip =~ "Changed by #{letter} "
      assert line =~ "#{letter} ·"
      refute strip <> line =~ "Former member"
    end

    test "a deleted account is a former member", %{conn: conn, scope: scope} do
      member = member_fixture(scope, :member)

      {strip, line} =
        version_of(conn, scope, member.scope, fn _version ->
          {:ok, _} = Apiary.Accounts.delete_user(member.scope)
        end)

      assert strip =~ "Changed by Former member "
      assert line =~ "Former member"
      refute strip <> line =~ Apiary.Accounts.User.short_name(member.user.email)
    end

    test "a person who is not a member of the organisation is named by their account",
         %{conn: conn, scope: scope} do
      member = member_fixture(scope, :member)
      user = Apiary.AccountsFixtures.user_fixture()

      {strip, line} =
        version_of(conn, scope, member.scope, fn version ->
          version |> Ecto.Changeset.change(changed_by_id: user.id) |> Apiary.Repo.update!()
        end)

      letter = "#{String.upcase(String.first(user.email))} #{user.email}"
      assert strip =~ "Changed by #{letter} "
      assert line =~ "#{letter} ·"
      refute strip <> line =~ "Former member"
    end
  end

  describe "history" do
    setup %{scope: scope} do
      # The diff's lines around a change: with no list between the mode and the deny.
      Apiary.ConnectionsFixtures.no_runtime_hosts!()
      {:ok, rule} = Policy.allow(scope, nil, %{host: "registry.example"})
      # A deny is in the document, so it renders a version; a lock renders the same bytes.
      {:ok, _} = Policy.deny(scope, nil, %{host: "telemetry.example"})
      {:ok, _} = Policy.lock(scope, rule)
      {:ok, _} = Policy.set_mode(scope, "enforce")
      :ok
    end

    test "every change with who, the version it made or that it made none",
         %{conn: conn, user: user, scope: scope} do
      # The list heads the setup's changes "Today": in a day of the reader's, clear of
      # midnight (`Apiary.Midnight`).
      reader_at_noon(user)
      view = open(conn, scope, "/policy/history")

      assert text(view, "#history-summary") =~ "5 changes"
      assert text(view, "#history-summary") =~ "4 versions"

      assert text(view, "#history-list") =~
               "#{String.upcase(String.first(user.email))} #{user.email} (you) switched the workspace's default mode from observe to enforce"

      # One letter a row: the sentence's subject, with no letter column beside it.
      summaries =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#history-list details > summary")

      assert Enum.count(summaries) == 5
      {changes, [first_version]} = Enum.split(summaries, 4)

      for summary <- changes do
        assert summary |> LazyHTML.query("abbr[data-tip]") |> Enum.count() == 1
        assert summary |> LazyHTML.query(".avatar") |> Enum.count() == 0
      end

      # Version 1 is no person's: no letter.
      assert first_version |> LazyHTML.query("abbr[data-tip]") |> Enum.count() == 0

      assert text(view, "#history-list") =~ "allowed registry.example"
      assert text(view, "#history-list") =~ "denied telemetry.example"
      assert text(view, "#history-list") =~ "locked registry.example"
      assert text(view, "#history-list") =~ "no new version"
      assert text(view, "#history-list") =~ "Today"
      assert text(view, "#history-foot") =~ "Showing 5 of 5."
    end

    test "opening a change is in the URL and shows its diff in rules and in lines",
         %{conn: conn, scope: scope} do
      change = Enum.find(Policy.list_changes(scope, nil, 1).items, &(&1.action == "mode_changed"))
      view = open(conn, scope, "/policy/history")

      view |> element("#chg-#{change.id}-summary") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/history?change=#{change.id}"))

      assert has_element?(view, "#chg-#{change.id}[open]")
      assert text(view, "#chg-#{change.id}-diff") =~ "Removed: Mode observe"
      assert text(view, "#chg-#{change.id}-diff") =~ "Added: Mode enforce"

      assert text(view, "#chg-#{change.id}-diff .q-dlines:not(.q-dlines-sem) .q-del") =~
               ~s("mode" : "observe")

      assert text(view, "#chg-#{change.id}-diff .q-dlines:not(.q-dlines-sem) .q-add") =~
               ~s("mode" : "enforce")

      assert text(view, "#chg-#{change.id}-diff") =~ ~s("deny")
      assert text(view, "#chg-#{change.id}-diff") =~ "telemetry.example"
      assert text(view, "#chg-#{change.id}-diff") =~ "Open v4"

      view |> element("#chg-#{change.id}-summary") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/history"))
    end

    test "another workspace's change opens nothing", %{conn: conn, scope: scope} do
      other = scope_fixture()
      {:ok, _} = Policy.allow(other, nil, %{host: "secret.example"})
      [change, _first_version] = Policy.list_changes(other, nil, 1).items

      view = open(conn, scope, "/policy/history?change=#{change.id}")
      refute has_element?(view, ".q-chg[open]")
      refute render(view) =~ "secret.example"

      view = open(conn, scope, "/policy/history?change=not-an-id&page=zzz")
      refute has_element?(view, ".q-chg[open]")
    end
  end

  describe "a version" do
    setup %{scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})
      :ok
    end

    test "the document tab shows the current one in place", %{conn: conn, scope: scope} do
      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/policy/document")

      render_async(view, 5_000)
      assert has_element?(view, "h2#policy-version-h", "Version 3")
      assert text(view, "#version-doc") =~ "v2 → v3 · 1 line added"

      # Done on the export comes back to the tab.
      view = open(conn, scope, "/policy/versions/3/export")
      view |> element("#export-done") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/document"))
      assert has_element?(view, "#policy-mode")
      assert has_element?(view, "h2#policy-version-h", "Version 3")
      assert_push_event(view, "policy:focus", %{id: "policy-version-h"})
    end

    test "the versions list leads to the Document tab for the version in force, to its page for an older one",
         %{conn: conn, scope: scope} do
      document = workspace_path(scope, "/policy/document")
      older = workspace_path(scope, "/policy/versions/2")

      # On the tab, the version in force is the page itself.
      view = open(conn, scope, "/policy/document")
      assert has_element?(view, "#ver-3[href='#{document}'][aria-current=page]")
      assert has_element?(view, "#ver-2[href='#{older}']")
      refute has_element?(view, "#ver-2[aria-current]")

      # Who made each version: the letter, the address its hint, no tab stop in the link.
      who = scope.user.email
      assert has_element?(view, ~s{#ver-3 small abbr[data-tip="#{who} (you)"]})
      refute has_element?(view, "#ver-3 small abbr[tabindex]")
      refute has_element?(view, "#ver-3 small[title]")

      # On the version in force's own page, its entry is the version shown, not the page.
      view = open(conn, scope, "/policy/versions/3")
      assert has_element?(view, "#ver-3[href='#{document}'][aria-current=true]")
      assert has_element?(view, "#ver-2[href='#{older}']")

      # On an older version's page, its entry is the page.
      view = open(conn, scope, "/policy/versions/2")
      assert has_element?(view, "#ver-2[href='#{older}'][aria-current=page]")
      assert has_element?(view, "#ver-3[href='#{document}']")
      refute has_element?(view, "#ver-3[aria-current]")
    end

    test "changes from the one before, the document, and the bytes as served",
         %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy/versions/3")
      {:ok, configuration} = Policy.get_configuration(scope, nil, 3)

      assert has_element?(view, "h1", "Version 3")

      # The frame's breadcrumb names the version after Policy; the Document tab is current.
      assert has_element?(
               view,
               "#breadcrumb a[href='#{workspace_path(scope, "/policy")}']",
               "Policy"
             )

      assert has_element?(view, "#breadcrumb [aria-current=page]", "Version 3")
      assert has_element?(view, "#policy-tabs-document[aria-current=page]")
      refute has_element?(view, "#policy-page nav.q-crumbs")
      assert text(view, "#policy-page") =~ "In force"
      assert text(view, "#version-strip") =~ "Allowed files.cdn.example"
      assert text(view, "#version-doc") =~ "v2 → v3 · 1 line added"
      assert text(view, "#version-lines .q-add") =~ ~s(Added: "files.cdn.example")
      assert has_element?(view, "#version-copy[data-copy='#{configuration.document}']")
      assert has_element?(view, "#ver-3[aria-current=true]")

      view |> element("#version-view button", "As served") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/versions/3?view=served"))

      assert text(view, "#version-doc") =~
               "#{byte_size(configuration.document)} bytes · sha256 over exactly these"

      html = view |> element("#version-served") |> render()
      assert html =~ Phoenix.HTML.safe_to_string(Phoenix.HTML.html_escape(configuration.document))

      view |> element("#version-view button", "Document") |> render_click()
      assert text(view, "#version-pretty") =~ ~s("mode" : "observe")
    end

    test "an older version is superseded, and says by which", %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy/versions/1")
      assert text(view, "#policy-page") =~ "Superseded"
      assert text(view, "#version-superseded") =~ "by v2 after"
      assert text(view, "#version-export") == "Export the version in force"
    end

    test "a version that is superseded while it is open stops saying it is in force",
         %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy/versions/3")
      assert text(view, "#policy-page") =~ "In force"

      {:ok, _} = Policy.allow(scope, nil, %{host: "later.example"})
      _ = render(view)

      assert text(view, "#policy-page") =~ "Superseded"
      assert text(view, "#version-superseded") =~ "by v4"
      assert has_element?(view, "#ver-4")
    end

    test "a version that does not exist, and one that is no number", %{conn: conn, scope: scope} do
      view = open(conn, scope, "/policy/versions/32")
      assert has_element?(view, "h2", "There is no version 32")

      assert has_element?(
               view,
               "a[href='#{workspace_path(scope, "/policy/versions/3")}']",
               "Open version 3"
             )

      view = open(conn, scope, "/policy/versions/abc?compare=x&view=y")
      assert has_element?(view, "h2", "There is no version abc")
    end

    test "export is a page at its own URL, with both texts and the caveats",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/acme/shop.git/*"]})
      view = open(conn, scope, "/policy/versions/4/export")
      {:ok, configuration} = Policy.get_configuration(scope, nil, 4)

      # A page of its own: the frame's breadcrumb back to the policy and the version, its
      # title, and no dialog, no tabs, no version view under it.
      assert has_element?(view, "section#policy-export")
      refute has_element?(view, "dialog#policy-export")
      assert has_element?(view, "h1#policy-export-h", "Export for a machine without a server")
      refute has_element?(view, "#export-crumbs")
      refute has_element?(view, "#policy-export nav")

      assert has_element?(
               view,
               "#breadcrumb a[href='#{workspace_path(scope, "/policy")}']",
               "Policy"
             )

      assert has_element?(
               view,
               "#breadcrumb a[href='#{workspace_path(scope, "/policy/versions/4")}']",
               "Version 4"
             )

      assert has_element?(view, "#breadcrumb [aria-current=page]", "Export")
      refute has_element?(view, "#policy-tabs")
      refute has_element?(view, "#version-export")
      assert text(view, "#export-lead") =~ "as of version 4"
      assert text(view, "#export-policy-text") =~ "# #{configuration.digest}"
      assert text(view, "#export-policy-text") =~ "/acme/shop.git/*"

      assert text(view, "#export-forager-text") =~
               "~/.config/qory/forager.yaml gateway : egress : mode"

      assert has_element?(
               view,
               "#export-download[download$='-policy.yaml'][href^='data:text/yaml']"
             )

      assert text(view, "#policy-export") =~
               "Deny rules and locks are already applied: the text lists what is denied and what remains allowed."

      # No *. deny covers a runtime's host: no note about one.
      refute text(view, "#policy-export") =~ "still blocks a runtime's host"
      refute has_element?(view, "#policy-export p span.font-mono", "*.")

      # The notes read as sentences, a space at each join, as a browser shows the text.
      notes =
        view
        |> element("#policy-export")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.replace(~r/\s+/, " ")

      assert notes =~ "what enforce would allow. The Forager file's egress section"
      assert notes =~ "narrows the Forager file's section. Paths need a wall"
      assert notes =~ "refuses to start the run. Keep a policy file outside the checkout."

      # The page's h1 takes the focus it is sent, as the page header's does.
      assert has_element?(view, "h1#policy-export-h.outline-none[tabindex='-1']")
      refute_push_event(view, "policy:focus", %{id: "policy-export-h"})

      # Done goes back to the Document tab, the version in force under the card.
      view |> element("#policy-export a", "Done") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/document"))
      assert has_element?(view, "h2#policy-version-h.outline-none[tabindex='-1']", "Version 4")
      assert_push_event(view, "policy:focus", %{id: "policy-version-h"})

      # The tab has no Export: the header's, on the other tabs, opens the page again.
      refute has_element?(view, "#version-export")
      refute has_element?(view, "#policy-export-button")
      view |> element("#policy-tabs-rules") |> render_click()

      export = workspace_path(scope, "/policy/versions/4/export")
      assert has_element?(view, "#policy-export-button[href='#{export}']")

      # From the version's own page, its Export opens the page, named in the browser's title.
      view = open(conn, scope, "/policy/versions/4")
      view |> element("#version-export") |> render_click()
      assert_patch(view, workspace_path(scope, "/policy/versions/4/export"))
      assert page_title(view) =~ "Export · Version 4 · Policy"
      assert_push_event(view, "policy:focus", %{id: "policy-export-h"})
    end

    test "export says a *. deny blocks a runtime's host only when one covers it",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.deny(scope, nil, %{host: "*.tracker.example"})
      assert {:ok, %{runtime_blocked: false}} = Policy.export(scope, nil)
      view = open(conn, scope, "/policy/versions/4/export")
      refute text(view, "#policy-export") =~ "still blocks a runtime's host"

      {:ok, _} = Policy.deny(scope, nil, %{host: "*.anthropic.com"})
      assert {:ok, %{runtime_blocked: true}} = Policy.export(scope, nil)
      view = open(conn, scope, "/policy/versions/5/export")

      # The text of the note and the suffix in code font, after the sentence before it.
      notes =
        view
        |> element("#policy-export")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.replace(~r/\s+/, " ")

      assert notes =~
               "what remains allowed. A *. deny still blocks a runtime's host that the text lists as allowed."

      assert has_element?(view, "#policy-export p span.font-mono", "*.")
    end

    test "the Document tab's document has Copy and Download in its bar, the tab no Export",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/acme/*"]})
      {:ok, configuration} = Policy.get_configuration(scope, nil, 4)
      view = open(conn, scope, "/policy/document")

      # Two small icon buttons on the bar's right, Copy then Download, named by their hints.
      bar = "#version-doc .q-docwell-bar"

      assert has_element?(
               view,
               "#{bar} button#version-copy.btn-square[aria-label=Copy][data-copy='#{configuration.document}']"
             )

      assert has_element?(view, "#{bar} .tooltip[data-tip=Copy] #version-copy")
      assert has_element?(view, "#{bar} [aria-live=polite]")

      # The hints open under the icons, flush with their right edge, so the well never
      # cuts them; Copy's reads Copied while the copy is confirmed.
      assert has_element?(
               view,
               "#{bar} .tooltip.tooltip-bottom.q-tip-end[data-tip=Copy][data-tip-done=Copied] button#version-copy[phx-hook=CopyToClipboard][data-copied-words=Copied]"
             )

      assert has_element?(
               view,
               "#{bar} .tooltip.tooltip-bottom.q-tip-end[data-tip=Download] #version-download"
             )

      assert has_element?(
               view,
               "#{bar} a#version-download.btn-square[aria-label=Download][download='run-configuration.json'][href^='data:application/json;base64,']"
             )

      # Download saves the document as served: the bytes Copy copies.
      assert downloaded(view) == configuration.document

      assert has_element?(view, "#{bar} .tooltip[data-tip=Download] #version-download")
      [copy, download] = order(view, ~w(version-copy version-download))
      assert copy < download
      refute has_element?(view, "#{bar}", "Copy document")

      # The export page keeps its policy file and its own Download.
      export = open(conn, scope, "/policy/versions/4/export")

      assert has_element?(
               export,
               "#export-download[download$='-policy.yaml'][href^='data:text/yaml']"
             )

      refute attribute(export, "#export-download", "href") ==
               attribute(view, "#version-download", "href")

      # The one place: no Export in the page's header or the version's head on this tab.
      refute has_element?(view, "#policy-export-button")
      refute has_element?(view, "#version-export")

      # The sentence under the document reads with its space.
      assert name(view, "#version-doc-note") =~ ~s(Shown indented for reading. "As served" is)

      # The other tabs keep the header's Export.
      for rest <- ~w(/policy /policy/targets /policy/history) do
        assert has_element?(open(conn, scope, rest), "a#policy-export-button"), rest
      end

      # A version's own page keeps Copy document and its Export.
      for rest <- ~w(/policy/versions/4 /policy/versions/2) do
        view = open(conn, scope, rest)
        assert has_element?(view, "#version-copy", "Copy document"), rest
        assert has_element?(view, "#version-export"), rest
        refute has_element?(view, "#version-download"), rest
      end
    end

    test "a deny rule is in the document, and the note under it says nothing otherwise",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.deny(scope, nil, %{host: "tracker.example"})

      for rest <- ~w(/policy/document /policy/versions/4) do
        view = open(conn, scope, rest)
        assert text(view, "#version-doc") =~ ~s("deny"), rest
        assert text(view, "#version-doc") =~ ~s("tracker.example"), rest
        refute text(view, "#version-doc-note") =~ "Deny rules", rest
        refute text(view, "#version-doc-note") =~ "what it lists", rest
      end
    end

    test "with hosts alone, Download is on the bar too: the document as served",
         %{conn: conn, scope: scope} do
      {:ok, configuration} = Policy.get_configuration(scope, nil, 3)
      view = open(conn, scope, "/policy/document")
      bar = "#version-doc .q-docwell-bar"
      assert has_element?(view, "#{bar} .tooltip.q-tip-end #version-copy[aria-label=Copy]")

      assert has_element?(
               view,
               "#{bar} .tooltip.q-tip-end[data-tip=Download] a#version-download[aria-label=Download][download='run-configuration.json']"
             )

      assert downloaded(view) == configuration.document

      # The export page has no policy file here, and so no Download of its own.
      refute has_element?(open(conn, scope, "/policy/versions/3/export"), "#export-download")
    end

    test "only the version in force is exported", %{conn: conn, scope: scope} do
      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/policy/versions/2/export")

      assert text(view, "#export-lead") =~ "as of version 3"
      assert has_element?(view, "#breadcrumb a", "Version 3")
    end
  end

  describe "the sidebar" do
    test "a page that subscribes itself gets each change, whoever subscribed first",
         %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      view = open(conn, scope)

      # The hook subscribed before the page did: two subscriptions, one process.
      topic = Policy.topic(scope.workspace.id)
      assert Enum.count(Registry.keys(Apiary.PubSub, view.pid), &(&1 == topic)) == 2

      {:ok, _} = Policy.allow(scope, nil, %{host: "first.example"})
      _ = render(view)
      assert has_element?(view, "#policy-rules .q-host", "first.example")
      assert Enum.count(Registry.keys(Apiary.PubSub, view.pid), &(&1 == topic)) == 1

      {:ok, _} = Policy.allow(scope, nil, %{host: "second.example"})
      _ = render(view)
      assert has_element?(view, "#policy-rules .q-host", "second.example")
    end

    test "a page that never asked for the policy never gets its messages", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")

      {:ok, _} = Policy.set_mode(scope, "enforce")
      assert text(view, "#nav-policy-mode") == "enforce"
      assert Process.alive?(view.pid)
    end

    test "the mode word follows the policy on a page that does not", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      assert text(view, "#nav-policy-mode") == "observe"

      {:ok, _} = Policy.set_mode(scope, "enforce")

      assert render(view) =~
               "The workspace&#39;s default mode is enforce. Every repository follows it."

      assert text(view, "#nav-policy-mode") == "enforce"
    end
  end
end

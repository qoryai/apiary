defmodule ApiaryWeb.ConnectionLive.IndexTest do
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [tool_invocation_data: 1]
  import Apiary.RunListFixtures

  alias ApiaryWeb.RunComponents

  setup :register_and_log_in_user

  @denied %{
    "host" => "files.cdn.example",
    "decision" => "denied",
    "rule" => "",
    "outcome" => "refused"
  }
  @registry %{"host" => "registry.example", "rule" => "registry.example"}

  defp open(conn, %{workspace: _} = scope), do: open(conn, workspace_path(scope, "/network"))

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 2_000)
    view
  end

  # What the policy made of a row, and the links to it, are on the page only where the
  # instance has `security`; the rows are there in every configuration.
  defp security?, do: Apiary.Features.on?(:security)

  # The id of a target, acme/shop on github.example unless given, as the address writes it.
  defp tg(scope, system \\ "github.example", path \\ "acme/shop"),
    do: target_id(scope, system, path)

  # The line of a page narrowed to one target: its runs, its policy's link where there is
  # one, and the way back to every destination.
  defp target_note(target),
    do:
      "Showing #{target} only. Runs" <>
        if(security?(), do: " Its policy", else: "") <> " Show all hosts"

  # The narrowed line's words: a target's faint system joined to its path again, and a
  # link's punctuation to it.
  defp note(view) do
    view
    |> text("#connections-target-note")
    |> String.replace(" / ", "/")
    |> String.replace(~r/ ([.,])/, "\\1")
  end

  defp attribute(view, selector, name) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute(name)
    |> List.first()
  end

  defp dst(host), do: RunComponents.destination_id(%{host: host})

  # An open host's patterns, each with its attempts, in turn.
  defp paths(view, id) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("##{id}-paths :is(.q-pat-p, .q-pat-n)")
    |> Enum.map(&LazyHTML.text/1)
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  test "requires sign-in", %{scope: scope} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/#{scope.organisation}/#{scope.workspace}/network")
  end

  test "the breadcrumb ends with Network access, the page itself, whether the list is narrowed or not",
       %{conn: conn, scope: scope} do
    started_run(scope, shop(), egress: [@denied])

    view = open(conn, scope)
    assert crumbs(view) == [{"Network access", nil}]
    assert has_element?(view, "#breadcrumb [aria-current=page]", "Network access")

    narrowed = open(conn, workspace_path(scope, "/network?target=#{tg(scope)}"))
    assert crumbs(narrowed) == [{"Network access", nil}]
  end

  test "the page's old paths, the workspace's and a run's, send on here with the query, for good",
       %{conn: conn, scope: scope} do
    org = scope.organisation
    ws = scope.workspace

    for {old, new} <- [
          {~p"/#{org}/#{ws}/connections", ~p"/#{org}/#{ws}/network"},
          {~p"/#{org}/#{ws}/connections?decision=denied&since=30d",
           ~p"/#{org}/#{ws}/network?decision=denied&since=30d"},
          {~p"/#{org}/#{ws}/runs/r-1/connections?decision=denied",
           ~p"/#{org}/#{ws}/runs/r-1/network?decision=denied"}
        ] do
      assert redirected_to(get(conn, old), 301) == new
    end
  end

  @tag :feature_sets
  test "Qory Apiary: a request asked to wait is an attempt, a refusal is denied with its reason",
       %{conn: conn, scope: scope} do
    api = %{"host" => "run-api.qory.invalid", "port" => 80, "rule" => "wall:run-api"}
    wait = Map.merge(api, %{"decision" => "denied", "outcome" => "refused", "status" => 429})
    row = "##{dst("run-api.qory.invalid")}"
    denied_path = workspace_path(scope, "/network?decision=denied")

    started_run(scope, shop(), egress: [Map.put(api, "status", 200), wait, wait])

    view = open(conn, scope)
    assert has_element?(view, "#{row} .q-cx-split[title='1 allowed, 0 denied']")
    assert has_element?(view, "#{row} td.q-num.q-from-sm", "3")
    refute has_element?(view, "#{row}.q-denied")
    refute has_element?(view, "#{row} .q-why-l")
    refute has_element?(open(conn, denied_path), row)

    refused = Map.merge(wait, %{"status" => 403, "path" => "outside"})
    started_run(scope, shop(), egress: [refused, Map.put(api, "status", 200)])

    view = open(conn, denied_path)
    assert has_element?(view, "#{row} .q-cx-split[title='2 allowed, 1 denied']")

    if security?(),
      do:
        assert(
          has_element?(
            view,
            "#{row} .q-why-l[title='Rule wall:run-api. The wall denies it in either mode.']"
          )
        ),
      else: refute(has_element?(view, "#{row} .q-why-l"))
  end

  test "Qory Apiary: denied counts stored from requests asked to wait keep their number, with no reason",
       %{conn: conn, scope: scope} do
    row = "##{dst("run-api.qory.invalid")}"

    for {decision, status} <- [{"allowed", 200}, {"denied", 429}] do
      run =
        started_run(scope, shop(),
          egress: [
            %{
              "host" => "run-api.qory.invalid",
              "port" => 80,
              "rule" => "wall:run-api",
              "decision" => decision,
              "status" => status
            }
          ]
        )

      # As stored before a request asked to wait was no denial.
      Apiary.Repo.update_all(
        from(c in Apiary.Runs.Connection, where: c.run_id == ^run.id),
        set: [denied: 2, last_decision: decision]
      )
    end

    view = open(conn, scope)
    assert has_element?(view, "#{row} .q-cx-split[title='1 allowed, 4 denied']")
    refute has_element?(view, "#{row} .q-why-l")
    refute has_element?(view, "#{row} .q-cx-fold")
  end

  describe "empty and loading states" do
    test "nothing in range: widen it, with the limit of what is seen", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      assert has_element?(view, "h2", "No connections in the last 14 days")

      assert text(view, "#connections-empty") =~
               "Widen the range, or wait for a run to reach out."

      assert text(view, "#connections-empty") =~ "Only programs that honour the proxy"
      assert has_element?(view, "#nav-network[aria-current=page]")
    end

    test "the first render is the table's skeleton", %{conn: conn, scope: scope} do
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/network")
      assert html =~ "connections-loading"
      render_async(view, 2_000)
      refute has_element?(view, "#connections-loading")
    end

    test "filters that match nothing can be cleared", %{conn: conn, scope: scope} do
      started_run(scope, shop(), egress: [@registry])
      view = open(conn, ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=denied")
      assert has_element?(view, "h2", "No connections match these filters")
      view |> element("#connections-clear") |> render_click()
      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network")
    end

    test "filters that match nothing say so in words, and offer the last one to remove",
         %{conn: conn, scope: scope} do
      started_run(scope, shop(), egress: [@registry])

      view =
        open(conn, ~p"/#{scope.organisation}/#{scope.workspace}/network?host=nowhere.example")

      refute has_element?(view, ".hex-tile")
      assert text(view, "#connections-remove-last") == "Remove host:nowhere.example"
      view |> element("#connections-remove-last") |> render_click()
      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network")
    end
  end

  describe "tool invocations" do
    setup %{scope: scope} do
      call = tool_invocation_data(%{})

      refused =
        tool_invocation_data(%{
          "path" => "/media/acme/other/checkout.png",
          "path_rule" => "",
          "decision" => "denied",
          "outcome" => "refused"
        })
        |> Map.delete("status")

      started_run(scope, shop(), egress: [@registry, call, call, refused])
      :ok
    end

    @tag :feature_sets
    test "a tool's host is one row; its last attempt, a refused request, gives its reason",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      id = dst("files.tools.internal")

      # The host leads, no tool mark: the reason names the tool.
      assert text(view, "##{id} .q-dest") == "files.tools.internal"
      refute has_element?(view, "##{id} .q-dest-tool")
      assert has_element?(view, "##{id}.q-denied")
      assert text(view, "##{id}") =~ "2 / 1"

      if security?() do
        assert text(view, "##{id} .q-why") =~ "Host allowed, no path rule matches."
        assert text(view, "##{id} .q-why") =~ "Refused before reaching the tool files"
      else
        refute has_element?(view, "##{id} .q-why")
      end

      # Its paths, the call's and the refused one's, behind its chevron.
      view |> element("##{id}-toggle") |> render_click()

      assert text(view, "##{id}-paths") ==
               "/media/acme/shop/checkout.png 2 /media/acme/other/checkout.png 1"

      refute has_element?(view, "##{dst("registry.example")} .q-dest-tool")
    end

    test "tools=1 keeps the tool invocations, not the refused requests, and the Filter menu sets it",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      refute has_element?(view, "#connections-tools-form input[name=tools][checked]")

      view |> form("#connections-tools-form") |> render_change(%{"tools" => "1"})
      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network?tools=1")
      render_async(view, 2_000)

      assert has_element?(view, "#connections-tools-form input[name=tools][checked]")
      assert text(view, "#connections-token-tools") =~ "tools: yes"
      assert text(view, "#connections-summary") =~ "1 host matches"
      refute has_element?(view, "##{dst("registry.example")}")
      # The host of a tool invocation is kept whole.
      assert text(view, "##{dst("files.tools.internal")}") =~ "2 / 1"

      view |> element("#connections-token-tools a") |> render_click()
      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network")
    end
  end

  @tag :feature_sets
  test "a denial to a host longer than 255 bytes is a row with the host cut, and no rule from it",
       %{conn: conn, scope: scope} do
    long = String.duplicate("abcdefgh.", 33) <> "example"
    cut = String.duplicate("abcdefgh.", 28) <> "…"

    run =
      started_run(scope, shop(),
        egress: [Map.put(@denied, "host", long), Map.put(@denied, "host", long)]
      )

    assert run.denied_count == 2

    view = open(conn, scope)
    row = dst(cut)

    assert text(view, "#connections-view-denied") == "Denied 1"
    assert text(view, "##{row} .q-dest") == cut
    assert text(view, "##{row}") =~ "0 / 2 0 allowed, 2 denied"
    refute has_element?(view, "##{row}-allow")
    refute has_element?(view, "##{row}-deny")

    if security?() do
      tip = "No rule can name this host."

      assert has_element?(
               view,
               ~s(span##{row}-lock.q-act-lock[tabindex="0"][data-tip="#{tip}"][aria-label="#{tip}"])
             )
    end
  end

  describe "destinations across runs (C2, C3)" do
    setup %{scope: scope} do
      %{
        a:
          started_run(scope, shop(),
            about: %{"title" => "checkout-tax"},
            ago: 600,
            egress: [@registry, @denied, @denied]
          ),
        b:
          started_run(scope, shop("gitlab.example"),
            ago: 300,
            egress: [
              @registry,
              Map.merge(@registry, %{"decision" => "denied", "outcome" => "refused"}),
              @registry
            ]
          ),
        theirs: started_run(scope_fixture(), shop(), egress: [%{"host" => "secret.example"}])
      }
    end

    @tag :feature_sets
    test "one row per destination with its reason, denied first", %{conn: conn, scope: scope} do
      view = open(conn, scope)

      # The views count the destinations; a summary line is for a narrowed list only.
      assert text(view, "#connections-view-all") == "All 2"
      assert text(view, "#connections-view-denied") == "Denied 2"
      assert text(view, "#connections-view-allowed") == "Allowed 1"
      refute has_element?(view, "#connections-summary")
      assert has_element?(view, "#connections-status[role=status]")
      # A row's copy is said by the page's one announcer, not a live region a row.
      assert has_element?(view, "#copy-announcer[role=status]")
      refute has_element?(view, "#connections [aria-live]")
      assert has_element?(view, "#connections-sort-denied[aria-checked=true]")

      rows =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#destinations > tr.q-row")
        |> Enum.map(&(&1 |> LazyHTML.attribute("id") |> hd()))

      assert rows == [dst("files.cdn.example"), dst("registry.example")]

      # The title is the host; the split says allowed and denied in words, the denied
      # number red only when there is one.
      cdn = text(view, "##{dst("files.cdn.example")}")
      assert text(view, "##{dst("files.cdn.example")} .q-dest") == "files.cdn.example"
      assert cdn =~ "0 / 2 0 allowed, 2 denied"
      assert has_element?(view, "##{dst("files.cdn.example")} .q-cx-split .q-cx-bad", "2")
      assert has_element?(view, "##{dst("registry.example")} .q-cx-split .q-cx-bad", "1")

      if security?(),
        do: assert(cdn =~ "No rule matches. Enforce mode denies it."),
        else: refute(cdn =~ "No rule matches")

      # No Outcome column.
      refute cdn =~ "Refused"
      assert has_element?(view, "##{dst("files.cdn.example")}.q-denied")

      registry = text(view, "##{dst("registry.example")}")
      assert registry =~ "3 / 1"

      if security?(),
        do: assert(registry =~ "Rule registry.example · last attempt"),
        else: refute(registry =~ "Rule")

      refute registry =~ "Connected"

      refute render(view) =~ "secret.example"
      assert text(view, "#connections-footer") == "1–2 of 2"
    end

    test "a host opens onto its paths, each id named, with their attempts across runs",
         %{conn: conn, scope: scope} do
      pkg = &Map.put(@registry, "path", &1)

      started_run(scope, shop(),
        egress: [pkg.("/-/v1/packages/pk_41"), pkg.("/-/v1/packages/pk_42"), pkg.("/react")]
      )

      started_run(scope, shop("gitlab.example"), egress: [pkg.("/-/v1/packages/pk_7")])

      view = open(conn, scope)
      id = dst("registry.example")
      # A host with no path has nothing to open.
      refute has_element?(view, "##{dst("files.cdn.example")}-toggle")
      refute has_element?(view, "##{id}-paths")

      assert has_element?(
               view,
               ~s(##{id}-toggle[aria-expanded=false][aria-label="Paths of registry.example"])
             )

      view |> element("##{id}-toggle") |> render_click()
      assert has_element?(view, "##{id}-toggle[aria-expanded=true][aria-controls='#{id}-paths']")
      assert paths(view, id) == ["/-/v1/packages/{package}", "3", "/react", "1"]
      assert has_element?(view, "##{id}-paths .q-pat-p i", "{package}")
      # No heading, and the Runs column stays.
      refute has_element?(view, "##{id}-paths h3")
      assert has_element?(view, "##{id} .q-cx-runs", "4")

      view |> element("##{id}-toggle") |> render_click()
      refute has_element?(view, "##{id}-paths")
    end

    test "a destination the page does not hold opens nothing", %{conn: conn, scope: scope} do
      view = open(conn, scope)

      for params <- [
            %{"host" => "nowhere.example", "channel" => "session"},
            %{"host" => "REGISTRY.example"},
            %{"host" => ["registry.example"]},
            %{"id" => "dst-0"},
            %{}
          ] do
        render_click(view, "toggle_destination", params)
      end

      refute has_element?(view, "tr.q-sub")
    end

    test "two hosts that collide under a short hash have their own ids, and open one at a time",
         %{conn: conn, scope: scope} do
      # :erlang.phash2 gives both of these tuples the same number.
      pair = [{"h8601.example", 443, ""}, {"h24259.example", 443, ""}]
      assert [same, same] = Enum.map(pair, &:erlang.phash2/1)

      started_run(scope, %{},
        egress: [
          %{"host" => "h8601.example", "path" => "/a"},
          %{"host" => "h24259.example", "path" => "/a"}
        ]
      )

      view = open(conn, scope)

      [a, b] = ids = Enum.map(pair, fn {host, _port, _path} -> dst(host) end)
      assert a != b
      for id <- ids, do: assert(has_element?(view, "##{id}"))

      view |> element("##{a}-toggle") |> render_click()
      assert has_element?(view, "##{a}-paths")
      refute has_element?(view, "##{b}-paths")
      assert has_element?(view, "##{b}-toggle[aria-expanded=false]")
    end

    @tag :feature_sets
    test "every filter is the URL; per target is the page with repo set", %{
      conn: conn,
      scope: scope
    } do
      view =
        open(
          conn,
          workspace_path(scope, "/network?target=#{tg(scope, "gitlab.example")}")
        )

      assert note(view) == target_note("gitlab.example/acme/shop")

      assert has_element?(view, "##{dst("registry.example")}")
      refute has_element?(view, "##{dst("files.cdn.example")}")
      assert text(view, "#connections-summary") =~ "1 host matches across 1 run"
      assert text(view, "#connections-view-all") == "All 1"
      assert text(view, "#connections-view-denied") == "Denied 1"
      assert has_element?(view, "#connections-view-all[aria-current=page]")

      view |> element("#connections-view-allowed") |> render_click()

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?#{%{"decision" => "allowed", "target" => tg(scope, "gitlab.example")}}"
      )

      render_async(view, 2_000)
      assert has_element?(view, "#connections-view-allowed[aria-current=page]")
      refute has_element?(view, "#connections-token-decision")
      view |> element("#connections-token-target a") |> render_click()

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=allowed"
      )

      render_async(view, 2_000)
      refute has_element?(view, "##{dst("files.cdn.example")}")

      view |> form("#filter-host-form") |> render_change(%{"host" => "registry.example"})

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=allowed&host=registry.example"
      )

      view
      |> form("#filter-since-form")
      |> render_change(%{"since" => "1h", "_target" => ["since"]})

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=allowed&host=registry.example&since=1h"
      )
    end

    @tag :feature_sets
    test "a system with a colon filters and reads back", %{conn: conn, scope: scope} do
      started_run(scope, %{"forge" => "git.example:8443", "repository" => "acme/shop"},
        egress: [%{"host" => "colon.example"}]
      )

      view = open(conn, scope)
      value = tg(scope, "git.example:8443")
      view |> form("#filter-target-form") |> render_change(%{"target" => value})
      assert_patch(view, workspace_path(scope, "/network?target=#{value}"))

      render_async(view, 2_000)
      assert has_element?(view, "##{dst("colon.example")}")
      refute has_element?(view, "##{dst("registry.example")}")

      assert note(view) == target_note("git.example:8443/acme/shop")
    end

    test "the window is a token, seen:14d by default; the widest is 90 days, and stays", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)
      render_async(view, 2_000)
      assert text(view, "#connections-token-started") =~ "seen: 14d"
      # The default window is said, and is no filter the reader set.
      refute has_element?(view, "#connections-filter .q-listmenu-n")
      refute has_element?(view, "#filter-since-form input[value=all]")

      # Taking it away leaves the widest window, said and no longer removable.
      view |> element("#connections-token-started a") |> render_click()
      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network?since=90d")
      render_async(view, 2_000)
      assert text(view, "#connections-token-started") =~ "seen: 90d"
      assert text(view, "#connections-filter-value-since") == "last 90 days"
      refute has_element?(view, "#connections-token-started a")

      # A window the reader chose is a filter, and taking it away is the widest again.
      view
      |> form("#filter-since-form")
      |> render_change(%{"since" => "7d", "_target" => ["since"]})

      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network?since=7d")
      render_async(view, 2_000)
      assert text(view, "#connections-token-started") =~ "seen: 7d"
      assert has_element?(view, "#connections-filter .q-listmenu-n", "1")

      view |> element("#connections-token-started a") |> render_click()
      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/network?since=90d")
    end

    test "the query, the rail and the order are the page's controls", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)

      # Free text finds a host; a qualifier the page knows is a filter.
      view |> form("#connections-query", %{"q" => "decision:denied cdn"}) |> render_submit()

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=denied&q=cdn"
      )

      render_async(view, 2_000)
      assert has_element?(view, "##{dst("files.cdn.example")}")
      refute has_element?(view, "##{dst("registry.example")}")

      # The rail counts the runs of each target that reached out, under the other filters.
      rail = "#connections-rail-t-#{RunComponents.dom_token({"gitlab.example", "acme/shop"})}"
      view = open(conn, scope)
      assert text(view, "#connections-rail-all") == "All repositories 2"
      assert text(view, rail) =~ "1"
      view |> element(rail) |> render_click()

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?#{%{"target" => tg(scope, "gitlab.example")}}"
      )

      view |> element("#connections-sort-runs") |> render_click()

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?#{%{"sort" => "runs", "target" => tg(scope, "gitlab.example")}}"
      )
    end

    test "a host is isolated in its row and among the suggestions, so a bidi override reorders nothing",
         %{conn: conn, scope: scope} do
      host = "evil\u202Elpmaxe.<script>"
      started_run(scope, shop(), egress: [%{"host" => host, "rule" => ""}])

      view = open(conn, scope)
      # The row drops the override (`Apiary.ExternalText.line/1`) and isolates the rest.
      assert has_element?(view, ".q-cx-h > bdi", "evillpmaxe.<script>")

      assert render(view) =~ "<bdi>evillpmaxe.&lt;script&gt;</bdi>"

      view |> form("#connections-query", %{"q" => "evil"}) |> render_change()
      render_async(view, 2_000)

      # The suggestion reads cleaned, isolated; what it chooses is the host as sent.
      assert has_element?(
               view,
               "#connections-query-host-0 .q-suggest-v > bdi",
               "evillpmaxe.<script>"
             )

      assert render(view) =~
               "<span class=\"q-suggest-v\"><bdi>evillpmaxe.&lt;script&gt;</bdi></span>"

      assert view
             |> element("#connections-query-host-0")
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.attribute("data-value") == [host]

      refute render(view) =~ "elpmaxe.<script>"
    end

    test "a suggested host with nothing left to show reads marked, and chooses the host as sent",
         %{conn: conn, scope: scope} do
      host = "evil\u200B"
      blank = "\u200B\u2066"
      started_run(scope, shop(), egress: [%{"host" => host, "rule" => ""}])
      started_run(scope, shop(), egress: [%{"host" => blank, "rule" => ""}])

      view = open(conn, scope)
      view |> form("#connections-query", %{"q" => "\u200B"}) |> render_change()
      render_async(view, 2_000)

      options =
        view
        |> element("#connections-query-hosts")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[role=option]")

      labels = options |> LazyHTML.query(".q-suggest-v > bdi") |> Enum.map(&LazyHTML.text/1)
      values = LazyHTML.attribute(options, "data-value")

      assert Enum.zip(values, labels) |> Enum.sort() ==
               Enum.sort([{host, "evil"}, {blank, "\uFFFD\uFFFD"}])
    end

    test "a host's option, a token, its row and the narrowed names as a page shows them",
         %{conn: conn, scope: scope} do
      # A host and a target's path may carry a bidirectional override and a zero-width
      # space.
      host = "files\u202E.cdn\u200B.example"
      path = "acme/\u202Eshop\u200B"
      repository = &%{"forge" => "github.example", "repository" => &1}
      started_run(scope, repository.(path), egress: [%{"host" => host, "rule" => ""}])
      started_run(scope, repository.("\u202E\u200B"), egress: [%{"host" => host, "rule" => ""}])

      view = open(conn, scope)

      # The option reads cleaned, isolated; it picks the host as sent.
      assert has_element?(view, "#filter-host-form .q-filter-option bdi", "files.cdn.example")
      assert has_element?(view, ~s(#filter-host-form input[value="#{host}"]))

      assert has_element?(view, "##{dst(host)} .q-cx-h > bdi", "files.cdn.example")

      narrowed =
        open(
          conn,
          workspace_path(scope, "/network") <>
            "?" <>
            URI.encode_query(%{"target" => tg(scope, "github.example", path), "host" => host})
        )

      assert has_element?(narrowed, "#connections-token-host .q-tok-v > bdi", "files.cdn.example")

      assert has_element?(
               narrowed,
               ~s([aria-label="Runs, narrowed to acme/shop"])
             )

      # Only what the filter is matched by, an option's value, is as sent.
      refute narrowed
             |> render()
             |> String.replace(~s(value="#{host}"), "")
             |> String.replace(~r/ (data-copy|phx-value-host)="[^"]*"/, "") =~ "\u202E"
    end

    test "the query field suggests the hosts in range as one types; a choice is the host: filter",
         %{conn: conn, scope: scope} do
      started_run(scope, shop(),
        egress: for(n <- 1..10, do: %{"host" => "cdn#{n}.example", "rule" => ""})
      )

      view = open(conn, scope)

      # A combobox over a listbox of hosts, closed while nothing is typed.
      assert has_element?(
               view,
               ~s(#connections-query-input[role=combobox][aria-autocomplete=list][aria-controls="connections-query-hosts"][aria-expanded=false])
             )

      assert has_element?(
               view,
               "#connections-query-hosts[role=listbox][aria-label=Hosts][hidden]"
             )

      assert has_element?(view, "#connections-query-status[role=status]")

      # The hosts that hold the word, with their runs, and what a screen reader is told.
      view |> form("#connections-query", %{"q" => "registry"}) |> render_change()
      render_async(view, 2_000)
      assert has_element?(view, "#connections-query-input[aria-expanded=true]")

      assert has_element?(
               view,
               "#connections-query-hosts:not([hidden]) > li#connections-query-host-0[role=option][data-value='registry.example']"
             )

      assert text(view, "#connections-query-host-0") == "registry.example 2 runs"
      refute has_element?(view, "#connections-query-host-1")
      assert text(view, "#connections-query-status") == "1 host matches"

      # The word is the last of the field, `host:` or not; never more than 8 hosts.
      view
      |> form("#connections-query", %{"q" => "decision:denied host:cdn"})
      |> render_change()

      render_async(view, 2_000)
      assert has_element?(view, "#connections-query-host-7")
      refute has_element?(view, "#connections-query-host-8")
      assert text(view, "#connections-query-status") == "11 hosts match"

      # Another workspace's host is not one of them.
      view |> form("#connections-query", %{"q" => "secret"}) |> render_change()
      render_async(view, 2_000)
      refute has_element?(view, "#connections-query-host-0")
      assert text(view, "#connections-query-status") == "Nothing matches"

      # A word the query cannot match on matches nothing, rather than every host.
      view |> form("#connections-query", %{"q" => "reg\u0001"}) |> render_change()
      render_async(view, 2_000)
      refute has_element?(view, "#connections-query-host-0")
      assert text(view, "#connections-query-status") == "Nothing matches"

      # An empty word closes the list.
      view |> form("#connections-query", %{"q" => "registry "}) |> render_change()
      assert has_element?(view, "#connections-query-hosts[hidden]")
      assert has_element?(view, "#connections-query-input[aria-expanded=false]")

      # The choice is sent as the query, which makes it the host filter.
      view |> form("#connections-query", %{"q" => "registry"}) |> render_change()
      render_async(view, 2_000)

      view
      |> form("#connections-query", %{"q" => "host:registry.example"})
      |> render_submit()

      assert_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/network?host=registry.example"
      )

      assert has_element?(view, "#connections-query-hosts[hidden]")
    end

    test "the suggestions are of the destinations the view lists", %{conn: conn, scope: scope} do
      started_run(scope, shop(), egress: [%{"host" => "cdn1.example", "rule" => "cdn1.example"}])

      view = open(conn, scope)
      view |> form("#connections-query", %{"q" => "cdn"}) |> render_change()
      render_async(view, 2_000)
      assert text(view, "#connections-query-status") == "2 hosts match"

      # Denied: a host with only allowed attempts is not offered.
      view = open(conn, ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=denied")
      view |> form("#connections-query", %{"q" => "cdn"}) |> render_change()
      render_async(view, 2_000)
      assert text(view, "#connections-query-status") == "1 host matches"
      assert has_element?(view, "#connections-query-host-0[data-value='files.cdn.example']")
      refute has_element?(view, "#connections-query-host-1")
    end

    test "the rail counts destinations, the pinned targets first", %{conn: conn, scope: scope} do
      :ok = Apiary.Targets.pin(scope, Apiary.Targets.get(scope, "gitlab.example", "acme/shop"))
      view = open(conn, scope)
      render_async(view, 2_000)

      pinned = "#connections-rail-t-#{RunComponents.dom_token({"gitlab.example", "acme/shop"})}"
      shop = "#connections-rail-t-#{RunComponents.dom_token({"github.example", "acme/shop"})}"

      assert has_element?(view, "#connections-rail h3", "Pinned")
      assert has_element?(view, "#connections-rail h3", "Most hosts")
      refute has_element?(view, "#connections-rail h3", "Most runs")
      # github.example/acme/shop's one run reached two destinations.
      assert text(view, shop) =~ ~r{acme/shop 2$}
      assert text(view, pinned) =~ "1"
      # The views overlap, and the page says how they count.
      assert text(view, "#connections-views-note") ==
               "A host with both allowed and denied attempts counts in each."
    end

    test "a menu narrows on the server", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      # The box shows once a menu is long; what it sends narrows on the server.
      refute has_element?(view, "#filter-host-narrow")
      render_change(view, "narrow", %{"_filter" => "host", "q" => "cdn"})
      render_async(view, 2_000)
      assert has_element?(view, "#filter-host-search[value=cdn]")
      assert text(view, "#filter-host-form") =~ "files.cdn.example 1"
      refute text(view, "#filter-host-form") =~ "registry.example"
    end

    test "unknown values are dropped and the URL is rewritten", %{conn: conn, scope: scope} do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(
                 conn,
                 ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=denied&state=failed&group=task&x=1"
               )

      assert to == ~p"/#{scope.organisation}/#{scope.workspace}/network?decision=denied"
    end

    test "a target is its id: an unknown id, another workspace's and an older address are dropped and said",
         %{conn: conn, scope: scope} do
      other = scope_fixture()
      started_run(other, shop(), egress: [@registry])

      for query <- [
            "target=tg_0000000000000000",
            "target=#{tg(other)}",
            "target=acme%2Fshop",
            "system=gitlab.example&target=acme%2Fshop",
            "system=gitlab.example"
          ] do
        assert {:error, {:live_redirect, %{to: to}}} =
                 live(conn, workspace_path(scope, "/network?decision=denied&" <> query))

        assert to == workspace_path(scope, "/network?decision=denied"), query

        {:ok, view, _html} = live(conn, workspace_path(scope, "/network"))
        render_async(view, 2_000)
        render_patch(view, workspace_path(scope, "/network?" <> query))
        assert_patch(view, workspace_path(scope, "/network"))
        render_async(view, 2_000)

        assert text(view, "#connections-dropped") ==
                 "The link&#39;s target filter could not be read, so it is not applied.",
               query

        refute has_element?(view, "#connections-target-note")
        assert has_element?(view, "##{dst("registry.example")}")
      end
    end

    test "while batches land nothing moves; the reader asks again, and what was open stays open",
         %{conn: conn, scope: scope} do
      react = Map.put(@registry, "path", "/react")
      started_run(scope, shop(), ago: 2, egress: [react])
      view = open(conn, scope)
      id = dst("registry.example")
      view |> element("##{id}-toggle") |> render_click()
      assert text(view, "##{id}-paths") == "/react 1"
      refute has_element?(view, "#connections-refresh")

      started_run(scope, shop(), ago: 1, egress: [%{"host" => "new.example"}, react])
      assert has_element?(view, "#connections-refresh", "New activity")
      refute has_element?(view, "##{dst("new.example")}")

      view |> element("#connections-refresh") |> render_click()
      render_async(view, 2_000)
      assert has_element?(view, "##{dst("new.example")}")
      assert text(view, "##{id}-paths") == "/react 2"
      refute has_element?(view, "#connections-refresh")
    end
  end

  describe "narrowed to a target" do
    setup %{scope: scope} do
      started_run(scope, shop("github.com"), egress: [@registry])

      started_run(scope, %{"forge" => "github.com", "repository" => "acme/billing"},
        egress: [%{"host" => "billing.example"}]
      )

      %{shop: target_id(scope, "github.com", "acme/shop")}
    end

    @tag :feature_sets
    test "the line says so, with the target's runs, its policy and the whole list", %{
      conn: conn,
      scope: scope,
      shop: shop
    } do
      view = open(conn, workspace_path(scope, "/network?target=#{shop}"))

      assert note(view) == target_note("acme/shop")
      assert has_element?(view, "##{dst("registry.example")}")
      refute has_element?(view, "##{dst("billing.example")}")

      # The token and the rail stay, in a software workspace's words.
      assert has_element?(view, "#connections-token-target .q-tok-k", "repo:")
      assert text(view, "#connections-token-target") =~ "acme/shop"
      assert text(view, "#connections-rail-all") =~ "All repositories"

      assert attribute(view, "#connections-target-runs", "href") ==
               workspace_path(scope, "/runs?target=#{shop}")

      # The name leads to the target's page; out of the sentence, each link is named by it.
      assert attribute(view, "a#connections-target-name", "href") ==
               target_page_path(scope, "github.com", "acme/shop")

      assert attribute(view, "#connections-target-runs", "aria-label") ==
               "Runs, narrowed to acme/shop"

      assert attribute(view, "#connections-target-all", "aria-describedby") ==
               "connections-target-what"

      if security?() do
        assert attribute(view, "#connections-target-policy", "href") ==
                 target_page_path(scope, "github.com", "acme/shop", "/policy")

        assert attribute(view, "#connections-target-policy", "aria-describedby") ==
                 "connections-target-what"
      end

      # Its links differ from the text by more than their hue, and when "Show all
      # destinations" takes the line away, focus goes from it to the page's title.
      assert has_element?(view, "#connections-target-note a.q-link")
      assert has_element?(view, "#connections-target-note[phx-remove]")

      assert attribute(view, "#connections-target-all", "href") ==
               workspace_path(scope, "/network")

      # "Show all hosts" is a patch that pushes history, so Back narrows again.
      assert attribute(view, "#connections-target-all", "data-phx-link") == "patch"
      assert attribute(view, "#connections-target-all", "data-phx-link-state") == "push"

      # The sidebar's Runs and Network access carry the target; nothing else does.
      assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs?target=#{shop}")

      assert attribute(view, "#nav-network", "href") ==
               workspace_path(scope, "/network?target=#{shop}")

      assert attribute(view, "#nav-runs", "aria-label") == "Runs, narrowed to acme/shop"

      for {key, path} <- [overview: "", targets: "/targets", settings: "/settings"] do
        assert attribute(view, "#nav-#{key}", "href") == workspace_path(scope, path)
      end

      if security?(),
        do: assert(attribute(view, "#nav-policy", "href") == workspace_path(scope, "/policy"))
    end

    @tag :feature_sets
    test "only the target carries, and its system only where the path is shared", %{
      conn: conn,
      scope: scope,
      shop: shop
    } do
      view =
        open(conn, workspace_path(scope, "/network?target=#{shop}&decision=denied&since=7d"))

      assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs?target=#{shop}")

      assert attribute(view, "#connections-target-runs", "href") ==
               workspace_path(scope, "/runs?target=#{shop}")

      # "Show all hosts" drops the target and keeps the rest.
      assert attribute(view, "#connections-target-all", "href") ==
               workspace_path(scope, "/network?decision=denied&since=7d")

      started_run(scope, shop("gitlab.com"), egress: [@registry])
      gitlab = target_id(scope, "gitlab.com", "acme/shop")
      shared = workspace_path(scope, "/network?target=#{gitlab}")

      # Named rightly from the first render, before the listing lands.
      {:ok, _view, html} = live(conn, shared)

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#nav-runs")
             |> LazyHTML.attribute("href") ==
               [workspace_path(scope, "/runs?target=#{gitlab}")]

      # Its policy, too, is the target's from the first render, the system kept.
      if security?() do
        assert html
               |> LazyHTML.from_document()
               |> LazyHTML.query("#connections-target-policy")
               |> LazyHTML.attribute("href") ==
                 [target_page_path(scope, "gitlab.com", "acme/shop", "/policy")]
      end

      view = open(conn, shared)

      assert note(view) == target_note("gitlab.com/acme/shop")

      assert attribute(view, "a#connections-target-name", "href") ==
               target_page_path(scope, "gitlab.com", "acme/shop")

      assert attribute(view, "#connections-target-runs", "aria-label") ==
               "Runs, narrowed to gitlab.com/acme/shop"

      assert attribute(view, "#nav-runs", "href") ==
               workspace_path(scope, "/runs?target=#{gitlab}")

      assert attribute(view, "#connections-target-runs", "href") ==
               workspace_path(scope, "/runs?target=#{gitlab}")
    end

    test "the runs with no target: the line names them, Runs keeps them, nothing carries", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, %{}, egress: [%{"host" => "loose.example"}])

      view = open(conn, workspace_path(scope, "/network?target=none"))

      # No target, so no policy of its own to link to.
      assert note(view) ==
               "Showing Unassigned only. Runs Show all hosts"

      refute has_element?(view, "#connections-target-policy")
      assert has_element?(view, "##{dst("loose.example")}")
      refute has_element?(view, "##{dst("registry.example")}")
      refute has_element?(view, "##{dst("billing.example")}")

      assert attribute(view, "#connections-target-runs", "href") ==
               workspace_path(scope, "/runs?target=none")

      assert attribute(view, "#connections-target-all", "href") ==
               workspace_path(scope, "/network")

      # Not one target: the sidebar links plainly.
      assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs")
      assert attribute(view, "#nav-network", "href") == workspace_path(scope, "/network")
      assert attribute(view, "#nav-runs", "aria-label") == nil
      assert attribute(view, "#nav-network", "aria-label") == nil
    end

    test "the targets of one path on two systems, named together, cover both, with no one policy",
         %{conn: conn, scope: scope, shop: shop} do
      started_run(scope, shop("gitlab.com"), egress: [%{"host" => "mirror.example"}])
      gitlab = target_id(scope, "gitlab.com", "acme/shop")

      view =
        open(conn, workspace_path(scope, "/network?target=#{shop},#{gitlab}&decision=denied"))

      # It says it covers both, each system leading to the list narrowed to its target.
      assert note(view) ==
               "Showing acme/shop only, on github.com and gitlab.com. Runs Show all hosts"

      for id <- [shop, gitlab] do
        assert has_element?(
                 view,
                 ~s(#connections-target-what a[data-phx-link=patch][href="#{workspace_path(scope, "/network?decision=denied&target=#{id}")}"])
               ),
               id
      end

      refute has_element?(view, "a#connections-target-name")
      refute has_element?(view, "#connections-target-policy")
      refute has_element?(view, "#connections-rail [aria-current=true]")

      # The rows of both targets on the path, and of no other.
      view = open(conn, workspace_path(scope, "/network?target=#{shop},#{gitlab}"))
      assert has_element?(view, "##{dst("registry.example")}")
      assert has_element?(view, "##{dst("mirror.example")}")
      refute has_element?(view, "##{dst("billing.example")}")

      # The targets are carried as they were given.
      for selector <- ["#nav-runs", "#connections-target-runs"] do
        assert attribute(view, selector, "href") ==
                 workspace_path(scope, "/runs?target=#{shop}%2C#{gitlab}"),
               selector
      end

      assert attribute(view, "#nav-network", "href") ==
               workspace_path(scope, "/network?target=#{shop}%2C#{gitlab}")
    end

    test "targets on different paths, named together, have no line: the token names them", %{
      conn: conn,
      scope: scope,
      shop: shop
    } do
      billing = target_id(scope, "github.com", "acme/billing")
      view = open(conn, workspace_path(scope, "/network?target=#{billing},#{shop}"))

      assert has_element?(view, "##{dst("registry.example")}")
      assert has_element?(view, "##{dst("billing.example")}")
      refute has_element?(view, "#connections-target-note")
      assert text(view, "#connections-token-target") =~ "acme/billing,acme/shop"
      assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs")
    end

    test "the rail, the Filter menu and a typed repo: name the target as the line does and write its id",
         %{conn: conn, scope: scope, shop: shop} do
      billing = target_id(scope, "github.com", "acme/billing")
      shop_link = "#connections-rail-t-#{RunComponents.dom_token({"github.com", "acme/shop"})}"
      view = open(conn, workspace_path(scope, "/network?target=#{shop}"))

      # The rail marks the target, named by its path alone, and writes its id.
      assert has_element?(view, "#{shop_link}[aria-current=true]")
      refute has_element?(view, "#connections-rail-all[aria-current]")

      assert attribute(view, shop_link, "href") ==
               workspace_path(scope, "/network?target=#{shop}")

      # The Filter menu holds it once, chosen, by its id.
      values =
        view
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query("#filter-target-form input[name=target]")
        |> LazyHTML.attribute("value")

      assert Enum.count(values, &(&1 == shop)) == 1

      assert has_element?(
               view,
               ~s(#filter-target-form input[name=target][value='#{shop}'][checked])
             )

      # Choosing in the menu, or typing it, writes the id.
      view |> form("#filter-target-form") |> render_change(%{"target" => billing})
      assert_patch(view, workspace_path(scope, "/network?target=#{billing}"))

      view |> form("#connections-query", %{"q" => "repo:github.com/acme/shop"}) |> render_submit()
      assert_patch(view, workspace_path(scope, "/network?target=#{shop}"))

      # A name that names no target is search text: read, it matches no destination, and
      # the line names it as typed. It stays in the query, never in `target`.
      view |> form("#connections-query", %{"q" => "repo:acme/nowhere"}) |> render_submit()
      nowhere = "?q=target%3Aacme%2Fnowhere"
      assert_patch(view, workspace_path(scope, "/network" <> nowhere))
      render_async(view, 2_000)

      refute has_element?(view, "#connections-dropped")
      assert note(view) == "Showing acme/nowhere only. Runs Show all hosts"
      refute has_element?(view, "a#connections-target-name")
      refute has_element?(view, "##{dst("registry.example")}")
      assert text(view, "#connections-token-target") =~ "acme/nowhere"

      assert attribute(view, "#connections-target-runs", "href") ==
               workspace_path(scope, "/runs" <> nowhere)

      assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs" <> nowhere)

      # Where the path is shared, the rail and the line name the system.
      started_run(scope, shop("gitlab.com"), egress: [@registry])
      gitlab = target_id(scope, "gitlab.com", "acme/shop")
      view = open(conn, workspace_path(scope, "/network?target=#{gitlab}"))
      gitlab_link = "#connections-rail-t-#{RunComponents.dom_token({"gitlab.com", "acme/shop"})}"
      assert has_element?(view, "#{gitlab_link}[aria-current=true]")

      assert attribute(view, shop_link, "href") ==
               workspace_path(scope, "/network?target=#{shop}")

      view |> form("#connections-query", %{"q" => "repo:github.com/acme/shop"}) |> render_submit()
      assert_patch(view, workspace_path(scope, "/network?target=#{shop}"))
    end

    test "a typed name that names no target is named cleaned in the Runs link's label", %{
      conn: conn,
      scope: scope
    } do
      typed = "acme/\u202Enowhere\u200B"

      view =
        open(
          conn,
          workspace_path(scope, "/network?" <> URI.encode_query(%{"q" => "target:#{typed}"}))
        )

      assert attribute(view, "#connections-target-runs", "aria-label") ==
               "Runs, narrowed to acme/nowhere"
    end

    test "a target chosen in the Filter menu takes the place of a typed name, and the free text stays",
         %{conn: conn, scope: scope, shop: shop} do
      started_run(scope, %{}, egress: [@registry])

      for {typed, kept} <- [{"+registry", "q=registry&"}, {"", ""}], value <- [shop, "none"] do
        nowhere = "/network?q=target%3Aacme%2Fnowhere" <> typed
        view = open(conn, workspace_path(scope, nowhere))
        view |> form("#filter-target-form") |> render_change(%{"target" => value})
        assert_patch(view, workspace_path(scope, "/network?" <> kept <> "target=#{value}"))
        render_async(view, 2_000)

        refute note(view) =~ "nowhere"
        assert has_element?(view, "##{dst("registry.example")}")
      end
    end

    @tag :feature_sets
    test "a patch to another target names it and its policy at once", %{
      conn: conn,
      scope: scope,
      shop: shop
    } do
      view = open(conn, workspace_path(scope, "/network?target=#{shop}"))

      render_patch(
        view,
        workspace_path(scope, "/network?target=#{target_id(scope, "github.com", "acme/billing")}")
      )

      assert note(view) == target_note("acme/billing")

      assert attribute(view, "a#connections-target-name", "href") ==
               target_page_path(scope, "github.com", "acme/billing")

      if security?() do
        assert attribute(view, "#connections-target-policy", "href") ==
                 target_page_path(scope, "github.com", "acme/billing", "/policy")
      end

      # An id no target of the workspace has is dropped, and said.
      render_patch(view, workspace_path(scope, "/network?target=tg_0000000000000000"))
      assert_patch(view, workspace_path(scope, "/network"))
      refute has_element?(view, "#connections-target-note")
      assert has_element?(view, "#connections-dropped")
    end

    test "with many targets, the chosen one missing from the rail comes first", %{
      conn: conn,
      scope: scope
    } do
      for n <- 1..21 do
        started_run(scope, %{"forge" => "github.com", "repository" => "acme/r#{n}"},
          egress: [%{"host" => "a#{n}.example"}, %{"host" => "b#{n}.example"}]
        )
      end

      started_run(scope, %{"forge" => "github.com", "repository" => "acme/quiet"},
        egress: [%{"host" => "quiet.example"}]
      )

      quiet = "#connections-rail-t-#{RunComponents.dom_token({"github.com", "acme/quiet"})}"
      view = open(conn, workspace_path(scope, "/network"))
      refute has_element?(view, quiet)

      quiet_id = target_id(scope, "github.com", "acme/quiet")
      view = open(conn, workspace_path(scope, "/network?target=#{quiet_id}"))
      assert text(view, quiet) == "acme/quiet 1"
      assert has_element?(view, "#{quiet}[aria-current=true]")

      [_all, first | _] =
        view
        |> render()
        |> LazyHTML.from_document()
        |> LazyHTML.query("#connections-rail a")
        |> LazyHTML.attribute("id")

      assert "##{first}" == quiet
    end

    test "every way of clearing drops the target, and the sidebar then links plainly", %{
      conn: conn,
      scope: scope,
      shop: shop
    } do
      narrowed = workspace_path(scope, "/network?target=#{shop}")

      for selector <- [
            "#connections-target-all",
            "#connections-token-target a",
            "#connections-rail-all",
            "#connections-tokens-clear"
          ] do
        view = open(conn, narrowed)
        view |> element(selector) |> render_click()
        to = assert_patch(view)
        refute to =~ "target=", selector
        render_async(view, 2_000)
        refute has_element?(view, "#connections-target-note")
        assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs")
        assert attribute(view, "#nav-network", "href") == workspace_path(scope, "/network")
      end
    end

    test "a list not narrowed carries nothing", %{conn: conn, scope: scope} do
      view = open(conn, workspace_path(scope, "/network?decision=denied"))
      refute has_element?(view, "#connections-target-note")
      assert attribute(view, "#nav-runs", "href") == workspace_path(scope, "/runs")
      assert attribute(view, "#nav-runs", "aria-label") == nil
    end
  end
end

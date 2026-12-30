defmodule ApiaryWeb.RunLive.IndexTest do
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Apiary.RunListFixtures

  alias Apiary.Repo
  alias Apiary.Runs
  alias Apiary.Runs.{Liveness, Projector}
  alias ApiaryWeb.RunComponents

  setup :register_and_log_in_user

  defp open(conn, %{workspace: _} = scope), do: open(conn, workspace_path(scope, "/runs"))

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  defp runs(scope, query \\ ""), do: workspace_path(scope, "/runs") <> query

  defp row(run), do: "#run-#{run.public_id}"

  # The id of a target, acme/shop on github.example unless given, as the address writes it.
  defp tg(scope, system \\ "github.example", path \\ "acme/shop"),
    do: target_id(scope, system, path)

  # The log lines the page holds for its preview, whatever it renders.
  defp preview_lines(view) do
    %{socket: socket} = :sys.get_state(view.pid)
    socket.assigns.preview.lines
  end

  defp text(view, selector), do: view |> element(selector) |> render() |> plain()

  # A run of `events`, projected.
  defp transcript_run(scope, events) do
    run = run_fixture(scope)
    events_fixture(run, events)
    {:ok, run} = Projector.project(run)
    run
  end

  defp count_items(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.query("li") |> Enum.count()

  # A token as the query writes it: the qualifier, a colon and the value, one word.
  defp token(view, key), do: view |> text("#runs-token-#{key}") |> String.replace(": ", ":")

  # The words of a fragment, a space between any two elements.
  defp plain(html) do
    html
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace("&#39;", "'")
    |> String.replace("&quot;", "\"")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  test "requires sign-in", %{scope: scope} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/#{scope.organisation}/#{scope.workspace}/runs")
  end

  test "the breadcrumb ends with Runs, the page itself, whether the list is narrowed or not",
       %{conn: conn, scope: scope} do
    started_run(scope, shop())

    view = open(conn, scope)
    assert crumbs(view) == [{"Runs", nil}]
    assert has_element?(view, "#breadcrumb [aria-current=page]", "Runs")

    assert crumbs(open(conn, runs(scope, "?target=#{tg(scope)}"))) == [{"Runs", nil}]
  end

  describe "empty states" do
    test "no runs and no node: add a node, or, for a member, go to the nodes", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, scope)
      assert has_element?(view, "h2", "No runs yet")

      assert text(view, "#main") =~
               "A run appears here when a machine or pool of this workspace starts one."

      assert text(view, "#main") =~ "Add a machine, connect it, and start a run."

      assert has_element?(
               view,
               "#runs-new-node[href='#{workspace_path(scope)}/machines/new']",
               "New machine"
             )

      refute has_element?(view, "#runs-go-to-nodes")
      refute render(view) =~ "settings/keys"

      refute has_element?(view, "#runs")
      refute has_element?(view, "#runs-views")
      assert has_element?(view, "#nav-runs[aria-current=page]")
      refute has_element?(view, "#nav-runs-alive")
    end

    test "no runs and no node, for a member: an owner or admin adds nodes", %{scope: scope} do
      %{user: member} = member_fixture(scope, :member)
      view = open(log_in_user(build_conn(), member), scope)

      refute has_element?(view, "#runs-new-node")
      assert has_element?(view, "#main", "An owner or admin adds machines.")
      assert has_element?(view, "#runs-go-to-nodes[href='#{workspace_path(scope)}/machines']")
    end

    test "no runs, a node exists: go to the nodes, and listen", %{conn: conn, scope: scope} do
      Apiary.NodesFixtures.pool_fixture(scope)
      view = open(conn, scope)
      assert text(view, "#main") =~ "A machine posts once it is connected."

      assert has_element?(
               view,
               "#runs-go-to-nodes[href='#{workspace_path(scope)}/machines']",
               "Go to Machines"
             )

      refute has_element?(view, "#runs-new-node")
      assert render(view) =~ "Listening for the first run."
    end

    test "the first render is the table's skeleton, never a spinner", %{conn: conn, scope: scope} do
      started_run(scope, shop())
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      assert html =~ "runs-loading"
      assert html |> LazyHTML.from_document() |> LazyHTML.query("#runs .loading") |> Enum.empty?()
      # Its first column is the run's number, as a row's is.
      refute html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#runs-loading tr:first-child td:first-child .w-8")
             |> Enum.empty?()

      render_async(view)
      refute has_element?(view, "#runs-loading")
    end

    test "a family that matches nothing is named in the sentence, with the range",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())

      view = open(conn, runs(scope, "?state=failed,lost"))
      assert has_element?(view, "h2", "No runs ended badly.")
      assert has_element?(view, "#runs-hidden", "1 run is hidden by them.")

      view = open(conn, runs(scope, "?state=failed,lost&since=7d"))
      assert has_element?(view, "h2", "No runs ended badly in the last 7 days.")

      view = open(conn, runs(scope, "?state=completed&from=2026-09-01&to=2026-09-02"))
      assert has_element?(view, "h2", "No runs ended well from 1 Sept 2026 to 2 Sept 2026.")

      view = open(conn, runs(scope, "?state=cancelled"))
      assert has_element?(view, "h2", "No runs cancelled.")

      view = open(conn, runs(scope, "?state=cancelled&since=7d"))
      assert has_element?(view, "h2", "No runs cancelled in the last 7 days.")

      # A part of a family, or two families, is not one family's sentence.
      view = open(conn, runs(scope, "?state=failed"))
      assert has_element?(view, "h2", "No runs match these filters")

      view = open(conn, runs(scope, "?state=completed,failed,lost"))
      assert has_element?(view, "h2", "No runs match these filters")
    end

    test "filters that match nothing say how many runs they hide, with no table and no pages",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      started_run(scope, shop())
      view = open(conn, runs(scope, "?state=failed&host=gpu-01"))

      assert has_element?(view, "h2", "No runs match these filters")
      assert text(view, "#runs-hidden") == "2 runs are hidden by them."
      refute has_element?(view, "#runs")
      refute has_element?(view, "#runs-pager")

      # The last filter can go on its own, or every filter at once.
      assert text(view, "#runs-remove-last") == "Remove host:gpu-01"
      view |> element("#runs-remove-last") |> render_click()
      assert_patch(view, runs(scope, "?state=failed"))

      view |> element("#runs-clear") |> render_click()
      assert_patch(view, runs(scope))
      render_async(view)
      assert has_element?(view, "#runs tr.q-rl-row")
    end

    test "there is no default range: a run of any age is in the list", %{
      conn: conn,
      scope: scope
    } do
      old = started_run(scope, shop(), ago: 90 * 86_400)
      view = open(conn, scope)
      assert has_element?(view, row(old))
      refute has_element?(view, "#runs-token-started")
    end
  end

  describe "the list (U1, U5)" do
    test "one line per run: its state, its number, its title, its target, runtime, started, duration and denials",
         %{conn: conn, scope: scope} do
      run =
        started_run(scope, shop(),
          about: %{"title" => "checkout-tax"},
          ago: 125,
          egress: [%{"decision" => "denied", "rule" => ""}, %{}],
          exit: %{"state" => "failed", "exit_code" => 1, "duration_ms" => 411_000}
        )

      view = open(conn, scope)
      cells = text(view, row(run))

      assert cells =~ "Failed"
      refute cells =~ "exit 1"
      assert text(view, "#{row(run)} .q-rl-wi-text") == "checkout-tax"
      assert text(view, "#{row(run)} .q-rl-tg") == "acme/shop"
      assert cells =~ "claude 2.1.0"
      # No Host column: the host is in the preview and the Filter menu.
      refute cells =~ "dev-laptop"
      refute has_element?(view, "#runs th", "Host")
      assert cells =~ "2 minutes ago"
      assert cells =~ "6 m 51 s"
      assert has_element?(view, "#{row(run)} .q-st-failed .q-st-w:not(.sr-only)", "Failed")
      assert has_element?(view, "#{row(run)} .q-rl-denied", "1")

      # Run comes first, before State: the run's number alone, the link to its page,
      # named "Run 29" for a screen reader.
      assert has_element?(view, "#runs thead th:first-child.q-rl-rn", "Run")
      assert has_element?(view, "#runs thead th:nth-child(2).q-rl-st", "State")

      assert has_element?(
               view,
               ~s(#{row(run)} td:first-child.q-rl-rn a.q-rowlink[href="#{workspace_path(scope)}/runs/#{run.number}"][aria-label="Run #{run.number}"])
             )

      assert text(view, "#{row(run)} .q-rowlink") == "#{run.number}"

      # One notation: a path the workspace has on one system reads as the path alone.
      refute has_element?(view, "#{row(run)} .q-tname-sys")

      assert text(view, "#runs-view-all") == "All 1"
      assert text(view, "#runs-view-ended-badly") == "Ended badly 1"
      assert text(view, "#runs-view-denials") == "With denials 1"
      assert text(view, "#runs-footer") == "1–1 of 1"
      refute has_element?(view, "#runs-summary")
      # The status region is there before anything narrows the list, so what does is heard.
      assert has_element?(view, "#runs-status[role=status]")
    end

    test "a run that ended well is its dot and its word", %{
      conn: conn,
      scope: scope
    } do
      run = started_run(scope, shop(), exit: %{"state" => "succeeded", "exit_code" => 0})
      view = open(conn, scope)

      assert has_element?(view, "#{row(run)} .q-st-completed .q-st-w:not(.sr-only)", "Completed")
      refute has_element?(view, "#{row(run)} .q-rl-denied")
    end

    test "a run whose requests to Qory Apiary were only asked to wait has no denied mark", %{
      conn: conn,
      scope: scope
    } do
      wait = %{
        "host" => "run-api.qory.invalid",
        "rule" => "wall:run-api",
        "decision" => "denied",
        "status" => 429
      }

      waited = started_run(scope, shop(), egress: [wait, wait])
      refused = started_run(scope, shop(), egress: [wait, %{wait | "status" => 403}])

      view = open(conn, scope)
      refute has_element?(view, "#{row(waited)} .q-rl-denied")
      assert has_element?(view, "#{row(refused)} .q-rl-denied", "1")

      denied = open(conn, runs(scope, "?denials=1"))
      refute has_element?(denied, row(waited))
      assert has_element?(denied, row(refused))
    end

    test "a run cancelled at its time limit: Cancelled, its word shown, counted with the cancelled runs",
         %{conn: conn, scope: scope} do
      ended =
        started_run(
          scope,
          %{"forge" => "git.example.com", "repository" => "example-org/example-repo"},
          exit: %{"state" => "cancelled", "reason" => "timeout", "duration_ms" => 635_000}
        )

      failed = started_run(scope, shop(), exit: %{"state" => "failed", "exit_code" => 1})

      view = open(conn, scope)
      cells = text(view, row(ended))

      assert has_element?(
               view,
               "#{row(ended)} .q-st-cancelled .q-st-w:not(.sr-only)",
               "Cancelled"
             )

      refute has_element?(view, "#{row(ended)} .q-st-cancelled [data-tip]")
      assert cells =~ "10 m 35 s"
      assert text(view, row(failed)) =~ "claude 2.1.0"

      assert text(view, "#runs-view-all") == "All 2"
      assert text(view, "#runs-view-ended-badly") == "Ended badly 1"

      assert text(view, "#filter-state-form") =~
               "Ended well Completed Cancelled Cancelled 1 Stopped Stopped Ended badly Failed 1"

      view = open(conn, runs(scope, "?state=cancelled"))
      assert has_element?(view, row(ended))
      refute has_element?(view, row(failed))
      assert token(view, "state") == "state:cancelled"

      view = open(conn, runs(scope, "?state=completed"))
      refute has_element?(view, row(ended))
      assert token(view, "state") == "state:ended_well"

      view = open(conn, runs(scope, "?state=failed,lost"))
      refute has_element?(view, row(ended))
      assert has_element?(view, row(failed))
    end

    test "a run with no work item: its title, and under it what it is about, its kind and two subjects as text",
         %{conn: conn, scope: scope} do
      subject = fn type, ref -> %{"type" => type, "ref" => ref} end

      review =
        started_run(scope, shop(),
          about: %{
            "kind" => "Review",
            "title" => "Review the payment retry change",
            "subjects" => [
              Map.put(subject.("pull request", "#418"), "url", "https://git.example.com/pr/418"),
              Map.put(subject.("ticket", "ENG-21"), "url", "https://tracker.example.com/ENG-21"),
              subject.("incident", "INC-5")
            ]
          }
        )

      untitled =
        started_run(scope, shop(),
          about: %{
            "kind" => "Implementation",
            "subjects" => [subject.("pull request", "#412"), subject.("ticket", "ENG-17")]
          }
        )

      kind_only =
        started_run(scope, shop(),
          about: %{"kind" => "Demo recording", "title" => "Record the onboarding walkthrough"}
        )

      subject_only =
        started_run(scope, shop(), about: %{"subjects" => [subject.("ticket", "ENG-9")]})

      title_only = started_run(scope, shop(), about: %{"title" => "Fix the login redirect"})
      view = open(conn, scope)

      assert text(view, "#{row(review)} .q-rowlink") == "#{review.number}"
      assert text(view, "#{row(review)} .q-rl-wi-text") == "Review the payment retry change"
      line = "Review · pull request #418 · ticket ENG-21 · +1 more"
      assert text(view, "#{row(review)} .q-rl-about-wide") == line
      assert has_element?(view, ~s(#{row(review)} .q-rl-about-wide[title="#{line}"]))
      # Below 640 px one subject, so the count is not cut off.
      assert text(view, "#{row(review)} .q-rl-about-phone") ==
               "Review · pull request #418 · +2 more"

      # Text, never a link: the id's link covers the row.
      refute has_element?(view, "#{row(review)} .q-rl-about a")
      refute render(view) =~ "tracker.example.com"

      # No title: no work item, its number, and the line under it.
      assert text(view, "#{row(untitled)} .q-rowlink") == "#{untitled.number}"

      assert text(view, "#{row(untitled)} .q-rl-wi-none") == "No work item"

      assert text(view, "#{row(untitled)} .q-rl-about-wide") ==
               "Implementation · pull request #412 · ticket ENG-17"

      assert text(view, "#{row(untitled)} .q-rl-about-phone") ==
               "Implementation · pull request #412 · +1 more"

      assert text(view, "#{row(kind_only)} .q-rl-about") == "Demo recording"
      assert text(view, "#{row(subject_only)} .q-rl-about") == "ticket ENG-9"
      # A subject's type and ref are each isolated, so a bidi override reorders nothing; so
      # are the run's title and kind.
      assert has_element?(view, "#{row(subject_only)} .q-rl-about bdi", "ENG-9")
      assert has_element?(view, "#{row(review)} .q-rl-about-wide bdi", "#418")
      refute has_element?(view, "#{row(subject_only)} .q-rl-about-phone")
      # Neither a kind nor a subject: no line.
      refute has_element?(view, "#{row(title_only)} .q-rl-about")
    end

    test "a run's title and kind are isolated, without a bidi override to reorder anything", %{
      conn: conn,
      scope: scope
    } do
      title = "Fix the login\u202Eredirect"
      kind = "Implemen\u202Etation"
      run = started_run(scope, shop(), about: %{"title" => title, "kind" => kind})
      view = open(conn, scope)

      assert text(view, "#{row(run)} .q-rowlink") == "#{run.number}"
      assert has_element?(view, "#{row(run)} .q-rl-wi-text > bdi", "Fix the loginredirect")
      assert has_element?(view, ~s(#{row(run)} .q-rl-wi-text[title="Fix the loginredirect"]))
      assert has_element?(view, "#{row(run)} .q-rl-about bdi", "Implementation")
    end

    test "a run's title, kind and runtime as a page shows them, and the host in the Filter menu",
         %{conn: conn, scope: scope} do
      # A bidirectional override, a zero-width space and a control character; the run's
      # `about` keeps no control character, so the title is given one in the record.
      run =
        started_run(scope, shop(),
          runtime: "\u202Eclaude\u200B\a",
          host: "\u202Ebuild-02\u200B\a",
          about: %{"kind" => "\u202EReview\u200B"}
        )

      run = Repo.update!(Ecto.Changeset.change(run, about_title: "\u202EFix the login\u200B\a"))
      view = open(conn, scope)

      assert text(view, "#{row(run)} .q-rowlink") == "#{run.number}"
      assert has_element?(view, "#{row(run)} .q-rl-wi-text > bdi", "Fix the login\uFFFD")
      assert has_element?(view, ~s(#{row(run)} .q-rl-wi-text[title="Fix the login\uFFFD"]))
      assert has_element?(view, "#{row(run)} .q-rl-about bdi", ~r/^Review$/)
      assert has_element?(view, "#{row(run)} .q-rl-rt > span > bdi", "claude\uFFFD")

      assert text(view, "#filter-runtime-form") =~ "claude\uFFFD 1"
      assert text(view, "#filter-host-form") =~ "build-02\uFFFD 1"
    end

    test "a run's target, its node's instance and a filter's value as a page shows them",
         %{conn: conn, scope: scope} do
      # A target's labels may carry a bidirectional override and a zero-width space.
      path = "acme/\u202Eshop\u200B"
      host = "build\u202E-02"
      repository = &%{"forge" => "github.example", "repository" => &1}
      blank = started_run(scope, repository.("\u202E\u200B"), ago: 300)
      run = started_run(scope, repository.(path), ago: 30, host: host)
      run = Repo.update!(Ecto.Changeset.change(run, node_instance_id: "i-\u202E42"))
      view = open(conn, scope)

      assert text(view, "#{row(run)} .q-rl-tg") == "acme/shop"

      assert has_element?(
               view,
               ~s(#{row(run)} .q-rl-tg .q-tname[title="github.example/acme/shop"])
             )

      # A path sent with nothing left to show is marked, never n/a.
      assert text(view, "#{row(blank)} .q-rl-tg") == "\uFFFD\uFFFD"

      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)
      assert has_element?(view, "#{row(run)}[aria-current=true]")
      assert text(view, "#runs-preview .q-pv-m .q-tname") == "acme/shop"
      assert text(view, "#runs-preview-instance") == "i-42"
      assert text(view, "#runs-preview-run-id") == run.public_id

      render_hook(view, "select", %{"id" => Integer.to_string(blank.number)})
      render_async(view)
      assert has_element?(view, "#{row(blank)}[aria-current=true]")
      assert text(view, "#runs-preview .q-pv-m .q-tname") == "\uFFFD\uFFFD"

      narrowed =
        open(
          conn,
          runs(
            scope,
            "?" <>
              URI.encode_query(%{"target" => tg(scope, "github.example", path), "host" => host})
          )
        )

      assert token(narrowed, "host") == "host:build-02"
      assert has_element?(narrowed, "#runs-token-host .q-tok-v > bdi", "build-02")
      assert token(narrowed, "target") =~ ~r/^[a-z]+:acme\/shop$/

      assert has_element?(
               narrowed,
               ~s(#runs-narrowed-network[aria-label="Network access, narrowed to acme/shop"])
             )

      # Only what the filter is matched by, an option's value, is as sent.
      refute narrowed |> render() |> String.replace(~s(value="#{host}"), "") =~ "\u202E"
    end

    test "a host with nothing left to show is marked in the Filter menu, picking it as sent",
         %{conn: conn, scope: scope} do
      started_run(scope, shop(), host: "\u200B")
      view = open(conn, scope)

      assert has_element?(view, "#filter-host-form .q-filter-option > span > bdi", "\uFFFD")
      assert has_element?(view, ~s(#filter-host-form .q-filter-option > span[title="\uFFFD"]))
      assert has_element?(view, ~s(#filter-host-form input[value="\u200B"]))
    end

    test "a runtime and a host sent with nothing left to show are marked, never n/a or blank",
         %{conn: conn, scope: scope} do
      run = started_run(scope, shop(), host: " \u00A0")
      run = Repo.update!(Ecto.Changeset.change(run, runtime: "\u200B", runtime_version: nil))
      none = started_run(scope, shop(), ago: 60)
      none = Repo.update!(Ecto.Changeset.change(none, runtime: nil, host: nil))
      view = open(conn, scope)

      assert text(view, "#{row(run)} .q-rl-rt") == "\uFFFD"

      # A runtime never sent keeps n/a.
      assert text(view, "#{row(none)} .q-rl-rt") == "n/a"

      render_hook(view, "viewport", %{"wide" => true})
      render_hook(view, "select", %{"id" => Integer.to_string(run.number)})
      render_async(view)
      assert has_element?(view, "#runs-preview .q-pv-m bdi", "\uFFFD")
      refute text(view, "#runs-preview .q-pv-m") =~ "n/a"
    end

    test "a title with nothing left to show is no title: the row is its number", %{
      conn: conn,
      scope: scope
    } do
      run = started_run(scope, shop(), about: %{"title" => "\u202E\u200B"})
      view = open(conn, scope)

      refute has_element?(view, "#{row(run)} .q-rl-wi-text")
      assert text(view, "#{row(run)} .q-rl-wi-none") == "No work item"

      assert text(view, "#{row(run)} .q-rowlink") == "#{run.number}"
    end

    test "a run without a title is its number, a task an ordinary label; a pinged run is pending",
         %{
           conn: conn,
           scope: scope
         } do
      plain = started_run(scope, %{})
      task = started_run(scope, Map.put(shop(), "task", "Update the billing copy"))
      pending = run_fixture(scope)
      view = open(conn, scope)

      assert text(view, "#{row(plain)} .q-rowlink") == "#{plain.number}"
      assert has_element?(view, "#{row(plain)} .q-rl-tg", "n/a")

      assert text(view, "#{row(task)} .q-rowlink") == "#{task.number}"

      refute has_element?(view, "#{row(task)} .q-rl-about")
      refute render(view) =~ "Update the billing copy"

      cells = text(view, row(pending))
      assert cells =~ "Pending"
      assert text(view, "#{row(pending)} .q-rowlink") == "#{pending.number}"
      assert text(view, "#{row(pending)} .q-rl-rt") == "n/a"
    end

    test "a path on more than one system is written with its system", %{
      conn: conn,
      scope: scope
    } do
      github = started_run(scope, shop("github.example"))
      gitlab = started_run(scope, shop("gitlab.example"))
      api = started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      view = open(conn, scope)

      assert text(view, "#{row(github)} .q-rl-tg") == "github.example / acme/shop"
      assert text(view, "#{row(gitlab)} .q-rl-tg") == "gitlab.example / acme/shop"
      assert text(view, "#{row(api)} .q-rl-tg") == "acme/api"
    end

    test "a running run counts up; a quiet one is amber and says at least", %{
      conn: conn,
      scope: scope
    } do
      live_run = started_run(scope, shop(), ago: 100, heartbeat: {5, 90, 30})
      quiet = started_run(scope, shop("gitlab.example"), ago: 600, heartbeat: {47, 510, 30})
      view = open(conn, scope)

      assert has_element?(view, "#{row(live_run)} .q-st-running:not(.q-st-quiet)")
      assert has_element?(view, "#{row(live_run)} time[data-tick=duration]")
      refute has_element?(view, "#{row(live_run)} .q-quiet")

      # What Forager said had elapsed (90 s) plus the server time since it said so
      # (5 s): not the 100 s since Forager's own started_at.
      assert text(view, "#{row(live_run)} time[data-tick=duration]") =~ ~r/^1 m 3[567] s$/

      assert has_element?(
               view,
               "#{row(live_run)} time[data-tick=duration][data-base='90'][data-now]"
             )

      # the note is the state's, in its cell, where the list puts it under the word
      assert has_element?(view, "#{row(quiet)} td.q-rl-st .q-st-quiet > .q-quiet")

      assert text(view, "#{row(quiet)} .q-quiet") =~
               ~r/^No heartbeat for \d\d s \. Heartbeats are due every 30 s\./

      assert text(view, row(quiet)) =~ "at least 8 m 30 s"
    end

    test "a running run that never beat turns amber one default interval after it was first heard",
         %{conn: conn, scope: scope} do
      run = started_run(scope, shop(), ago: 5)
      view = open(conn, scope)
      refute has_element?(view, "#{row(run)} .q-quiet")

      Repo.update_all(Apiary.Runs.Run,
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -45, :second)]
      )

      send(view.pid, :quiet_tick)
      refute has_element?(view, "#{row(run)} .q-quiet")

      Runs.broadcast_changed(Repo.reload!(run))

      assert text(view, "#{row(run)} .q-quiet") =~
               ~r/^No heartbeat for 4\d s \. Heartbeats are due every 30 s\./

      assert render(view) =~ "Heartbeats are due every 30 s."
    end

    test "a run that ends as its provider refused every model key reads Stopped in place",
         %{conn: conn, scope: scope} do
      run = started_run(scope, shop(), ago: 5)
      view = open(conn, scope)
      assert text(view, row(run)) =~ "Running"

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [
            state: "failed",
            exit_state: "failed",
            exit_reason: "model_key_unauthorized",
            reason: "model_key_unauthorized",
            exited_at: DateTime.utc_now()
          ]
        )

      Runs.broadcast_changed(Repo.reload!(run))

      assert text(view, row(run)) =~ "Stopped"
      refute text(view, row(run)) =~ "Failed"
    end

    test "lost runs keep at least", %{conn: conn, scope: scope} do
      lost = started_run(scope, %{}, ago: 4000, heartbeat: {3000, 2490, 30})
      Liveness.check()
      view = open(conn, scope)

      assert text(view, row(lost)) =~ "Lost"
      assert text(view, row(lost)) =~ "at least 41 m 30 s"
    end

    test "a run that ended Lost by its exit shows the duration its exit gave; a silent one keeps at least",
         %{conn: conn, scope: scope} do
      session_lost =
        started_run(scope, shop(),
          exit: %{
            "state" => "failed",
            "exit_code" => -1,
            "reason" => "session_lost",
            "duration_ms" => 720_000
          }
        )

      gateway_lost =
        started_run(scope, shop("gitlab.example"),
          exit: %{
            "state" => "failed",
            "exit_code" => -1,
            "reason" => "gateway_lost",
            "duration_ms" => 720_000
          }
        )

      silent = started_run(scope, %{}, ago: 4000, heartbeat: {3000, 2490, 30})
      Liveness.check()
      view = open(conn, scope)

      for run <- [session_lost, gateway_lost] do
        assert has_element?(view, "#{row(run)} .q-st-lost")
        assert text(view, "#{row(run)} .q-rl-dur") == "12 m 00 s"
      end

      assert has_element?(view, "#{row(silent)} .q-st-lost")
      assert text(view, "#{row(silent)} .q-rl-dur") =~ ~r/^at least 41 m 30 s/
    end

    test "a run that did not start has an empty Duration cell and no Duration in its preview; a silent Lost run and a running one keep theirs",
         %{conn: conn, scope: scope} do
      refused = started_run(scope, shop(), about: %{"title" => "refused"})
      event_fixture(refused, 50, "run.refused", %{"code" => "image_unknown"})
      {:ok, refused} = Projector.project(refused)

      silent =
        started_run(scope, %{},
          about: %{"title" => "silent"},
          ago: 4000,
          heartbeat: {3000, 2490, 30}
        )

      Liveness.check()

      running =
        started_run(scope, shop("gitlab.example"), ago: 100, heartbeat: {5, 90, 30})

      view = open(conn, scope)

      assert has_element?(view, "#{row(refused)} .q-st-failed")
      assert has_element?(view, "#{row(refused)} td.q-rl-dur")
      assert text(view, "#{row(refused)} .q-rl-dur") == ""
      assert text(view, "#{row(silent)} .q-rl-dur") =~ ~r/^at least 41 m 30 s/
      assert text(view, "#{row(running)} .q-rl-dur") =~ ~r/^1 m 3\d s$/

      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      render_hook(view, "select", %{"id" => Integer.to_string(refused.number)})
      render_async(view)
      assert has_element?(view, "#runs-preview h2", "Run #{refused.number}")
      refute has_element?(view, "#runs-preview dt", "Duration")

      assert text(view, "#runs-preview .q-st-code") ==
               "The run's settings did not pass a check on the machine (image_unknown)."

      render_hook(view, "select", %{"id" => Integer.to_string(silent.number)})
      render_async(view)
      assert has_element?(view, "#runs-preview h2", "Run #{silent.number}")
      assert has_element?(view, "#runs-preview dt", "Duration")
      assert text(view, "#runs-preview .q-pv-kv") =~ "at least 41 m 30 s"
    end

    test "another workspace's runs are not listed", %{conn: conn, scope: scope} do
      mine = started_run(scope, shop())
      theirs = started_run(scope_fixture(), shop())
      view = open(conn, scope)

      assert has_element?(view, row(mine))
      refute has_element?(view, row(theirs))
      assert text(view, "#runs-view-all") == "All 1"
    end
  end

  describe "the workflow, the work item and how a run started" do
    @describetag needs: :factory

    setup %{scope: scope} do
      %{name: scope.user.email |> String.split("@") |> hd()}
    end

    defp walk(state, origin, workflow), do: %{state: state, origin: origin, workflow: workflow}

    test "the name of the workflow the claim handed over; an empty cell for none", %{
      conn: conn,
      scope: scope
    } do
      explore = started_run(scope, %{}, ago: 50)
      queue_run!(scope, explore, walk: walk(:resolved, :file, "explore-a-ticket"))
      prebuild = started_run(scope, %{}, ago: 40)
      queue_run!(scope, prebuild, step: "prebuild")
      pending = started_run(scope, %{}, ago: 30)
      queue_run!(scope, pending, walk: walk(:pending, nil, "explore-a-ticket"))
      none = started_run(scope, %{}, ago: 20)
      queue_run!(scope, none, walk: walk(:resolved, :none, nil))
      direct = started_run(scope, %{}, ago: 10)
      # A run whose kind is a workflow's id, as a run of the stage runner says it.
      kind = started_run(scope, %{}, ago: 5, about: %{"kind" => "explore-a-ticket"})
      view = open(conn, scope)

      assert has_element?(view, "#runs th.q-rl-wf", "Workflow")
      assert text(view, "#{row(explore)} .q-rl-wf-name") == "Analyze request"
      refute has_element?(view, "#{row(explore)} td.q-rl-wf-none")
      assert text(view, "#{row(kind)} .q-rl-about") == "Analyze request"

      # The cell of a run with no workflow, a run of the step prebuild from before among
      # them, is empty, with the class the phone hides, so a card shows nothing after the
      # id.
      for run <- [prebuild, pending, none, direct] do
        assert text(view, "#{row(run)} td.q-rl-wf-none") == ""
        refute has_element?(view, "#{row(run)} .q-rl-wf-name")
        refute has_element?(view, "#{row(run)} .q-rl-wf-step")
      end

      refute render(view) =~ "Prebuild"
    end

    @tag needs: [:factory, :workflow_model]
    test "under the workflow, the stage that placed the run and its round, where it adds to the name",
         %{conn: conn, scope: scope} do
      version = Apiary.Processes.current(scope.workspace)
      stage = fn name -> Enum.find(version.document["stages"], &(&1["name"] == name))["id"] end

      build = started_run(scope, %{}, ago: 20)

      queue_run!(scope, build,
        attempt: 4,
        of: 6,
        walk: walk(:resolved, :file, "implement"),
        queued: [
          process_version_id: version.id,
          stage_id: stage.("Build"),
          round: 2,
          loop_entry: 0
        ]
      )

      explore = started_run(scope, %{}, ago: 10)

      queue_run!(scope, explore,
        walk: walk(:resolved, :setting, "explore-a-ticket"),
        queued: [
          process_version_id: version.id,
          stage_id: stage.("Explore"),
          round: 2,
          loop_entry: 0
        ]
      )

      view = open(conn, scope)

      assert text(view, "#{row(build)} .q-rl-wf") == "implement Build · round 2"
      assert text(view, "#{row(build)} .q-rl-stage") == "Build · round 2"
      assert text(view, "#{row(build)} .q-rl-sb") == "The workspace's process"
      refute has_element?(view, "#{row(explore)} .q-rl-stage")
    end

    test "the work item, a link to its page; a run with none: its title, else No work item", %{
      conn: conn,
      scope: scope
    } do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})
      linked = started_run(scope, %{}, ago: 30)
      queue_run!(scope, linked, work_item: work_item)
      titled = started_run(scope, %{}, ago: 20, about: %{"title" => "Nightly dependency check"})
      untitled = started_run(scope, %{}, ago: 10)
      view = open(conn, scope)

      assert has_element?(view, "#runs th.q-rl-wi", "Work item")
      label = "##{work_item.number} Say hello"

      assert has_element?(
               view,
               ~s(#{row(linked)} a.q-rl-wi-link[href="#{workspace_path(scope)}/work/#{work_item.number}"][title="#{label}"]),
               "Say hello"
             )

      assert text(view, "#{row(linked)} .q-rl-wi-link") == label
      # The run's number stays the link that covers the row.
      assert text(view, "#{row(linked)} .q-rl-rn a.q-rowlink") == "#{linked.number}"

      assert text(view, "#{row(titled)} .q-rl-wi-text") == "Nightly dependency check"
      refute has_element?(view, "#{row(titled)} .q-rl-wi-link")
      assert text(view, "#{row(untitled)} .q-rl-wi-none") == "No work item"
    end

    test "a work item that moved to another workspace: its title alone, and no target from it",
         %{conn: conn, scope: scope} do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})
      run = started_run(scope, %{})
      queue_run!(scope, run, work_item: work_item)
      elsewhere = Apiary.OrganisationsFixtures.workspace_fixture(scope.organisation)

      Repo.update_all(
        from(w in Apiary.WorkItems.WorkItem, where: w.id == ^work_item.id),
        set: [workspace_id: elsewhere.id]
      )

      view = open(conn, scope)

      assert text(view, "#{row(run)} .q-rl-wi-text") == "Say hello"
      refute has_element?(view, "#{row(run)} .q-rl-wi-link")
      refute text(view, row(run)) =~ "##{work_item.number}"
      # Its target is the other workspace's: no Target column, no rail.
      refute has_element?(view, "#runs th.q-rl-tg")
      refute has_element?(view, "#runs-rail")
    end

    test "each way a run starts, by who did it", %{conn: conn, scope: scope, name: name} do
      user = scope.user
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)

      first = started_run(scope, %{}, ago: 70)
      queue_run!(scope, first, work_item: work_item)

      work_item_event!(work_item, :answered, user, %{"take_in" => 1, "attempt" => 1})
      answered = started_run(scope, %{}, ago: 60)
      queue_run!(scope, answered, work_item: work_item, attempt: 2)

      work_item_event!(work_item, :explore_again, user, %{"take_in" => 1, "attempt" => 3})
      again = started_run(scope, %{}, ago: 50)
      queue_run!(scope, again, work_item: work_item, attempt: 3)

      requeued = started_run(scope, %{}, ago: 40)

      # A send of the review comments, at the gate and while questions wait, on a second
      # work item.
      sent_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Send them"})
      queue_run!(scope, started_run(scope, %{}, ago: 65), work_item: sent_item)

      for attempt <- [1, 2] do
        work_item_event!(sent_item, :answered, user, %{
          "take_in" => 1,
          "attempt" => attempt,
          "count" => 1,
          "review_comments" => ["c1"]
        })
      end

      at_gate = started_run(scope, %{}, ago: 64)
      queue_run!(scope, at_gate, work_item: sent_item, attempt: 2)
      while_asked = started_run(scope, %{}, ago: 63)
      queue_run!(scope, while_asked, work_item: sent_item, attempt: 3)

      queue_run!(scope, requeued,
        work_item: work_item,
        attempt: 4,
        of: 4,
        queued: [image_requeue: true]
      )

      work_item_event!(work_item, :taken_in, user, %{"take_in" => 2})
      second = started_run(scope, %{}, ago: 30)
      queue_run!(scope, second, work_item: work_item, take_in: 2)

      test_item = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})
      # A Set up test work item: no connection, no source item.
      Repo.update!(
        Ecto.Changeset.change(test_item,
          test: true,
          connection_id: nil,
          adapter_id: nil,
          item_id: nil,
          external_ref: nil,
          url: nil
        )
      )

      tested = started_run(scope, %{}, ago: 20)
      queue_run!(scope, tested, work_item: test_item, walk: walk(:resolved, :builtin, "hello"))

      direct = started_run(scope, %{}, ago: 10)
      view = open(conn, scope)

      assert has_element?(view, "#runs th.q-rl-sb", "Started by")

      for {run, words} <- [
            {first, "Taken in by #{name}"},
            {answered, "Attempt 2 of 3, after answers from #{name}"},
            {at_gate, "Attempt 2 of 3, after a comment from #{name}"},
            {while_asked, "Attempt 3 of 3, after a comment from #{name}"},
            {again, "Explore again by #{name}"},
            {requeued, "Queued again after a missing image"},
            {second, "Taken in again by #{name}"},
            {tested, "Test run by #{name}"},
            {direct, "qory run on a machine"}
          ] do
        assert text(view, "#{row(run)} td.q-rl-sb") == words
        # Where the table is narrow, the same words sit under the work item.
        assert text(view, "#{row(run)} .q-rl-wi .q-rl-sb-under") == words
      end

      assert text(view, "#{row(tested)} .q-rl-wf-name") == "hello"
    end

    test "a person no longer there is a former member; no record is n/a", %{
      conn: conn,
      scope: scope
    } do
      assert RunComponents.started_by_words({:taken_in, Ecto.UUID.generate()}, %{}) ==
               "Taken in by Former member"

      assert RunComponents.started_by_words({:comment, 2, 3, Ecto.UUID.generate()}, %{}) ==
               "Attempt 2 of 3, after a comment from Former member"

      assert RunComponents.started_by_words({:explore_again, Ecto.UUID.generate(), "Draft"}, %{}) ==
               "Draft again by Former member"

      assert RunComponents.started_by_words({:explore_again, Ecto.UUID.generate(), nil}, %{}) ==
               "Explore again by Former member"

      unexplained = started_run(scope, %{})
      queue_run!(scope, unexplained, attempt: 2)
      view = open(conn, scope)

      assert text(view, "#{row(unexplained)} td.q-rl-sb") == "n/a"
      refute has_element?(view, "#{row(unexplained)} .q-rl-sb-under")
    end

    test "the Target column and the rail only where a run has a target, a work item's too", %{
      conn: conn,
      scope: scope
    } do
      plain = started_run(scope, %{})
      view = open(conn, scope)

      refute has_element?(view, "#runs th", "Repository")
      refute has_element?(view, "#{row(plain)} .q-rl-tg")
      refute has_element?(view, "#runs-rail")

      # A run whose start gave no target takes its work item's.
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      claimed = started_run(scope, %{}, ago: 5)
      queue_run!(scope, claimed, work_item: work_item)
      view = open(conn, scope)

      assert has_element?(view, "#runs th.q-rl-tg")
      assert text(view, "#{row(claimed)} .q-rl-tg") == "acme/shop"
      assert text(view, "#{row(plain)} .q-rl-tg") == "n/a"
      # The rail counts the runs' targets: neither run has one of its start.
      refute has_element?(view, "#runs-rail")

      started_run(scope, shop(), ago: 1)
      view = open(conn, scope)
      assert has_element?(view, "#runs-rail")
      assert text(view, "#runs-rail-none") =~ "Unassigned 2"
    end

    test "item: narrows the list to a work item's runs, from the query and the Filter menu", %{
      conn: conn,
      scope: scope
    } do
      hello = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Say hello"})
      other = Apiary.WorkItemsFixtures.work_item_fixture(scope, %{title: "Fix the web shop"})
      mine = started_run(scope, %{}, ago: 30)
      queue_run!(scope, mine, work_item: hello)
      theirs = started_run(scope, %{}, ago: 20)
      queue_run!(scope, theirs, work_item: other)
      direct = started_run(scope, %{}, ago: 10)
      view = open(conn, scope)

      assert has_element?(
               view,
               ~s(#runs-query-input[placeholder="Filter runs, e.g. state:failed item:3 started:>2026-10-01"])
             )

      assert has_element?(view, "#runs-filter-open-item", "Work item")
      assert text(view, "#filter-item-form") =~ "##{hello.number} Say hello 1"
      assert text(view, "#filter-item-form") =~ "##{other.number} Fix the web shop 1"

      view |> form("#runs-query", %{"q" => "item:##{hello.number}"}) |> render_submit()
      assert_patch(view, runs(scope, "?item=#{hello.number}"))
      render_async(view)
      assert has_element?(view, row(mine))
      refute has_element?(view, row(theirs))
      refute has_element?(view, row(direct))
      assert token(view, "item") == "item:#{hello.number}"

      view |> form("#filter-item-form") |> render_change(%{"item" => "#{other.number}"})
      assert_patch(view, runs(scope, "?item=#{other.number}"))
      render_async(view)
      assert has_element?(view, row(theirs))
      refute has_element?(view, row(mine))

      # A number that cannot be a work item's is dropped, and the page ends on every run.
      assert {:error, {:live_redirect, %{to: to}}} = live(conn, runs(scope, "?item=0"))
      assert to == runs(scope)
    end

    test "workflow: and the Workflow section narrow the list to a workflow's runs", %{
      conn: conn,
      scope: scope
    } do
      replies = started_run(scope, %{}, ago: 30)
      queue_run!(scope, replies, queued: [workflow: "write-reply"])
      checks = started_run(scope, %{}, ago: 20)
      queue_run!(scope, checks, queued: [workflow: "check-reply"])
      view = open(conn, scope)

      assert has_element?(view, "#runs-filter-open-workflow", "Workflow")
      assert text(view, "#filter-workflow-form") =~ "write-reply 1"

      view |> form("#filter-workflow-form") |> render_change(%{"workflow" => "write-reply"})
      assert_patch(view, runs(scope, "?workflow=write-reply"))
      render_async(view)
      assert has_element?(view, row(replies))
      refute has_element?(view, row(checks))
      assert token(view, "workflow") == "workflow:write-reply"

      view |> form("#runs-query", %{"q" => "workflow:check-reply"}) |> render_submit()
      assert_patch(view, runs(scope, "?workflow=check-reply"))
      render_async(view)
      assert has_element?(view, row(checks))
      refute has_element?(view, row(replies))
    end

    test "workflow: finds a test work item's run by the workflow its row shows", %{
      conn: conn,
      scope: scope
    } do
      # One run that had a session, whose record has the stage's workflow, and one with none.
      started = started_run(scope, %{}, ago: 30)

      {1, _} =
        Repo.update_all(from(s in Apiary.Runs.SessionRecord, where: s.run_id == ^started.id),
          set: [workflow: "write-reply"]
        )

      runs = [started, run_fixture(scope)]

      for run <- runs do
        queue_run!(scope, run,
          queued: [workflow: "write-reply"],
          walk: walk(:resolved, :builtin, "hello")
        )
      end

      view = open(conn, scope)
      assert text(view, "#filter-workflow-form") =~ "hello 2"
      refute text(view, "#filter-workflow-form") =~ "write-reply"

      view |> form("#runs-query", %{"q" => "workflow:hello"}) |> render_submit()
      assert_patch(view, runs(scope, "?workflow=hello"))
      render_async(view)

      for run <- runs, do: assert(text(view, "#{row(run)} .q-rl-wf-name") == "hello")

      view |> form("#runs-query", %{"q" => "workflow:write-reply"}) |> render_submit()
      assert_patch(view, runs(scope, "?workflow=write-reply"))
      render_async(view)
      for run <- runs, do: refute(has_element?(view, row(run)))
    end

    test "machine-type: narrows the list to the runs queued on a machine type", %{
      conn: conn,
      scope: scope
    } do
      large = started_run(scope, %{}, ago: 30)
      queue_run!(scope, large, queued: [machine_type: "large"])
      standard = started_run(scope, %{}, ago: 20)
      queue_run!(scope, standard, queued: [machine_type: "standard"])
      direct = started_run(scope, %{}, ago: 10)
      view = open(conn, scope)

      view |> form("#runs-query", %{"q" => "machine-type:large"}) |> render_submit()
      assert_patch(view, runs(scope, "?machine_type=large"))
      render_async(view)
      assert has_element?(view, row(large))
      refute has_element?(view, row(standard))
      refute has_element?(view, row(direct))
      assert token(view, "machine_type") == "machine-type:large"
    end

    test "the header says what the list shows; a card on a phone is the row's cells", %{
      conn: conn,
      scope: scope
    } do
      run = started_run(scope, %{})
      queue_run!(scope, run, walk: walk(:resolved, :file, "explore-a-ticket"))
      view = open(conn, scope)

      assert render(view) =~
               "Every run in this workspace, with its workflow, its work item and how it started."

      # The phone grid places these cells (assets/css/app.css, below 640 px).
      assert has_element?(view, "table#runs.q-rl-list")

      for class <- ~w(q-rl-st q-rl-rn q-rl-wf q-rl-wi q-rl-when q-rl-dur q-rl-den) do
        assert has_element?(view, "#{row(run)} td.#{class}")
      end
    end
  end

  describe "views, the query and the Filter menu (U4)" do
    setup %{scope: scope} do
      %{
        failed:
          started_run(scope, shop(),
            about: %{"title" => "fix-cart"},
            ago: 300,
            host: "build-02",
            egress: [%{"decision" => "denied", "rule" => ""}],
            exit: %{"state" => "failed", "exit_code" => 1}
          ),
        running:
          started_run(scope, shop("gitlab.example"), about: %{"title" => "mirror-sync"}, ago: 100)
      }
    end

    test "the views are tabs with their counts, each a link that keeps the other filters", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, runs(scope, "?host=build-02"))

      assert has_element?(view, "#runs-views[aria-label=Views]")
      assert has_element?(view, "#runs-view-all[aria-current=page]", "All")
      assert text(view, "#runs-view-all") == "All 1"
      assert text(view, "#runs-view-alive") == "Alive 0"
      assert text(view, "#runs-view-ended-badly") == "Ended badly 1"

      view |> element("#runs-view-alive") |> render_click()

      assert_patch(
        view,
        runs(scope, "?host=build-02&state=queued%2Cpending%2Crunning%2Ccancelling")
      )

      render_async(view)
      assert has_element?(view, "#runs-view-alive[aria-current=page]")
      refute has_element?(view, "#runs-view-all[aria-current]")
      # The view says the states: no token repeats them.
      refute has_element?(view, "#runs-token-state")

      view |> element("#runs-view-denials") |> render_click()
      assert_patch(view, runs(scope, "?denials=1&host=build-02"))
    end

    test "a copied URL reproduces the view, its filters as tokens", %{
      conn: conn,
      failed: failed,
      running: running,
      scope: scope
    } do
      view =
        open(
          conn,
          runs(
            scope,
            "?state=failed&target=#{tg(scope)}&runtime=claude&host=build-02&denials=1&since=24h"
          )
        )

      assert has_element?(view, row(failed))
      refute has_element?(view, row(running))

      # acme/shop is on two systems here: its token names the system.
      assert token(view, "target") == "repo:github.example/acme/shop"
      assert token(view, "state") == "state:failed"
      assert token(view, "started") == "started:24h"
      assert token(view, "denied") == "denied:yes"
      assert has_element?(view, "#runs-token-runtime a[aria-label='Remove runtime:claude']")
      assert text(view, "#runs-summary") =~ "1 run matches"
      assert has_element?(view, "#runs-status[role=status] #runs-summary")

      # The Filter menu says what each section is set to.
      assert text(view, "#runs-filter-value-state") == "Failed"
      assert text(view, "#runs-filter-value-since") == "last 24 hours"
      assert text(view, "#runs-filter-value-denials") == "With denials"

      view |> element("#runs-tokens-clear") |> render_click()
      assert_patch(view, runs(scope))
    end

    test "the query: qualifiers become the URL's filters, the rest is the free text", %{
      conn: conn,
      failed: failed,
      running: running,
      scope: scope
    } do
      view = open(conn, scope)

      view
      |> form("#runs-query", %{"q" => "state:failed repo:acme/shop fix"})
      |> render_submit()

      # acme/shop is on two systems: the path alone is each of its targets, by their ids.
      both = "#{tg(scope)}%2C#{tg(scope, "gitlab.example")}"
      assert_patch(view, runs(scope, "?q=fix&state=failed&target=#{both}"))
      render_async(view)
      assert has_element?(view, row(failed))
      refute has_element?(view, row(running))
      assert has_element?(view, "#runs-query-input[value=fix]")
      assert token(view, "target") == "repo:acme/shop"

      # A token goes with its button, and the rest stays.
      view |> element("#runs-token-state a") |> render_click()
      assert_patch(view, runs(scope, "?q=fix&target=#{both}"))

      # The free text alone: a run's title, id or target.
      view |> form("#runs-query", %{"q" => "mirror"}) |> render_submit()
      assert_patch(view, runs(scope, "?q=mirror&target=#{both}"))
      render_async(view)
      assert has_element?(view, row(running))
      refute has_element?(view, row(failed))

      view
      |> form("#runs-query", %{"q" => String.slice(failed.public_id, 0, 11)})
      |> render_submit()

      render_async(view)
      assert has_element?(view, row(failed))
      refute has_element?(view, row(running))
    end

    test "a query word that cannot be read is said, and nothing else changes", %{
      conn: conn,
      scope: scope
    } do
      view = open(conn, runs(scope, "?host=build-02"))
      view |> form("#runs-query", %{"q" => "state:bogus"}) |> render_submit()
      assert_patch(view, runs(scope, "?host=build-02"))
      render_async(view)
      assert text(view, "#runs-dropped") == "state:bogus could not be read, so it is not applied."

      # The reader's next change takes the notice away.
      view |> element("#runs-view-alive") |> render_click()
      refute has_element?(view, "#runs-dropped")
    end

    test "the Filter menu: one dialog of sections, each counted from the data, patching the URL",
         %{conn: conn, running: running, scope: scope} do
      view = open(conn, scope)

      assert has_element?(
               view,
               "#runs-filter-button[aria-controls=runs-filter-panel]",
               "Filter"
             )

      assert has_element?(view, "#runs-filter-panel[role=group]")

      for key <- ~w(target state runtime host node since denials) do
        assert has_element?(view, "#runs-filter-open-#{key}")
        assert has_element?(view, "#runs-filter-section-#{key}[role=group]")
      end

      # A task is an ordinary label: no section, and no "No task".
      refute has_element?(view, "#runs-filter-open-task")
      refute has_element?(view, "#runs-filter-section-task")
      refute render(view) =~ "No task"

      # The rail does the Target section's work from 1280 px.
      assert has_element?(view, "#runs-filter-open-target.q-norail")
      assert has_element?(view, "#runs-filter-open-state .q-fm-meta", "state:")

      assert text(view, "#filter-state-form") =~ "Running 1"
      assert text(view, "#filter-state-form") =~ "Failed 1"
      assert text(view, "#filter-host-form") =~ "build-02 1"

      view |> form("#filter-state-form") |> render_change(%{"state" => ["running"]})
      assert_patch(view, runs(scope, "?state=running"))
      render_async(view)
      assert has_element?(view, row(running))

      view |> form("#filter-host-form") |> render_change(%{"host" => "build-02"})
      assert_patch(view, runs(scope, "?host=build-02&state=running"))

      view |> form("#filter-denials-form") |> render_change(%{"denials" => "1"})
      assert_patch(view, runs(scope, "?denials=1&host=build-02&state=running"))

      # Nothing matches: the empty state clears them, and the line that counts is not there.
      render_async(view)
      refute has_element?(view, "#runs-summary")
      view |> element("#runs-clear") |> render_click()
      assert_patch(view, runs(scope))
    end

    test "the Node section: the nodes the runs ran on, by name, in place of the access key",
         %{conn: conn, running: running, scope: scope} do
      node = Apiary.NodesFixtures.node_fixture(scope, %{name: "build-01"})

      Apiary.Runs.Run
      |> Apiary.Repo.get!(running.id)
      |> Ecto.Changeset.change(node_id: node.id)
      |> Apiary.Repo.update!()

      view = open(conn, scope)
      assert has_element?(view, "#runs-filter-open-node", "Machine or pool")
      refute has_element?(view, "#runs-filter-open-key")
      assert text(view, "#filter-node-form") =~ "build-01 1"

      view |> form("#filter-node-form") |> render_change(%{"node" => "build-01"})
      assert_patch(view, runs(scope, "?node=build-01"))
      render_async(view)
      assert has_element?(view, row(running))
    end

    test "the State section reads as five families, each heading a checkbox over its states",
         %{conn: conn, scope: scope} do
      view = open(conn, scope)
      form = "#filter-state-form"

      for {key, name} <- [
            {"alive", "Every alive state"},
            {"ended_well", "Every state that ended well"},
            {"cancelled", "Every cancelled state"},
            {"paused", "Every stopped state"},
            {"ended_badly", "Every state that ended badly"}
          ] do
        assert has_element?(
                 view,
                 "#{form} .q-filter-family input[name=family_#{key}][value='1'][aria-label='#{name}']"
               )
      end

      # Every state shows under its family, counted when a run has it.
      assert text(view, form) =~
               "Alive Queued Pending Running 1 Cancelling Ended well Completed Cancelled Cancelled Stopped Stopped Ended badly Failed 1 Lost"

      refute has_element?(view, "#{form} input[name='state[]'][value=closed]")

      refute has_element?(view, "#{form} input[name=family_alive][checked]")
      refute has_element?(view, "#{form} input[name=family_alive][aria-checked]")
    end

    test "the State section and the views count every state in its family",
         %{conn: conn, scope: scope} do
      # Beside the setup's running and failed runs.
      at = DateTime.add(DateTime.utc_now(), -60, :second)

      for state <- ~w(pending running completed failed cancelled lost paused),
          do: run_fixture(scope, %{state: state, started_at: at})

      view = open(conn, scope)
      form = "#filter-state-form"

      headings =
        render(view)
        |> LazyHTML.from_document()
        |> LazyHTML.query("#{form} .q-filter-family")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

      assert headings == ["Alive", "Ended well", "Cancelled", "Stopped", "Ended badly"]

      assert text(view, form) =~
               "Alive Queued Pending 1 Running 2 Cancelling Ended well Completed 1 Cancelled Cancelled 1 Stopped Stopped 1 Ended badly Failed 2 Lost 1"

      for state <- ~w(pending running completed failed cancelled lost paused),
          do: assert(has_element?(view, "#{form} input[name='state[]'][value=#{state}]"))

      assert text(view, "#runs-view-all") == "All 9"
      assert text(view, "#runs-view-alive") == "Alive 3"
      assert text(view, "#runs-view-ended-badly") == "Ended badly 3"
    end

    test "ticking a family fills its states into the URL, and the view is that family's",
         %{conn: conn, failed: failed, running: running, scope: scope} do
      view = open(conn, scope)

      # Without the page's script: the heading alone, the state boxes as the form has them.
      view
      |> form("#filter-state-form")
      |> render_change(%{"_target" => ["family_ended_badly"], "family_ended_badly" => "1"})

      assert URI.decode(assert_patch(view)) ==
               "#{workspace_path(scope)}/runs?state=failed,lost"

      render_async(view)
      assert has_element?(view, row(failed))
      refute has_element?(view, row(running))
      assert has_element?(view, "#runs-view-ended-badly[aria-current=page]")
      assert text(view, "#runs-filter-value-state") == "ended badly"
      assert has_element?(view, "#filter-state-form input[name=family_ended_badly][checked]")
      refute has_element?(view, "#filter-state-form input[name=family_ended_badly][aria-checked]")

      # With the script, which ticks the family's boxes before the change is sent.
      view
      |> form("#filter-state-form")
      |> render_change(%{
        "_target" => ["family_alive"],
        "family_alive" => "1",
        "state" => ~w(queued pending running cancelling failed lost)
      })

      assert URI.decode(assert_patch(view)) ==
               "#{workspace_path(scope)}/runs?state=queued,pending,running,cancelling,failed,lost"

      render_async(view)
      assert text(view, "#runs-filter-value-state") == "alive, ended badly"
      assert token(view, "state") == "state:alive,ended_badly"

      # Unticking a heading takes its states out. A browser leaves an unticked box out of
      # the form it sends, which the test client would merge back in from the DOM: the
      # event is sent as the browser would.
      render_change(view, "filter", %{
        "_filter" => "state",
        "_target" => ["family_ended_badly"],
        "state" => ~w(queued pending running cancelling failed lost)
      })

      assert URI.decode(assert_patch(view)) ==
               "#{workspace_path(scope)}/runs?state=queued,pending,running,cancelling"
    end

    test "a family with some of its states chosen is mixed, and the token reads the states",
         %{conn: conn, scope: scope} do
      view = open(conn, runs(scope, "?state=failed"))

      assert has_element?(
               view,
               "#filter-state-form input[name=family_ended_badly][aria-checked=mixed]"
             )

      refute has_element?(view, "#filter-state-form input[name=family_ended_badly][checked]")
      refute has_element?(view, "#filter-state-form input[name=family_alive][aria-checked]")
      assert token(view, "state") == "state:failed"
      assert has_element?(view, "#runs-view-all[aria-current=page]")
    end

    test "the Started section: every run, a preset, dates", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      assert has_element?(view, "#filter-since-form input[name=since][value=all][checked]")
      refute has_element?(view, "#runs-filter-value-since")

      view
      |> form("#filter-since-form")
      |> render_change(%{"since" => "30d", "_target" => ["since"]})

      assert_patch(view, runs(scope, "?since=30d"))

      view
      |> form("#filter-since-form")
      |> render_change(%{"from" => "2026-09-14", "to" => "2026-09-16", "_target" => ["to"]})

      assert_patch(view, runs(scope, "?from=2026-09-14&to=2026-09-16"))
      render_async(view)
      assert token(view, "started") == "started:2026-09-14..2026-09-16"
      assert text(view, "#runs-filter-value-since") == "14 Sept 2026 to 16 Sept 2026"

      view |> element("#runs-token-started a") |> render_click()
      assert_patch(view, runs(scope))
    end

    test "Sort: newest, oldest, longest, most denials", %{
      conn: conn,
      failed: failed,
      running: running,
      scope: scope
    } do
      view = open(conn, scope)

      # The button names the order in force; its label says it in full.
      assert has_element?(view, "#runs-sort-button[aria-label='Sort: newest first']", "Newest")
      assert has_element?(view, "#runs-sort-newest[role=menuitemradio][aria-checked=true]")

      view |> element("#runs-sort-oldest") |> render_click()
      assert_patch(view, runs(scope, "?sort=oldest"))
      render_async(view)

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#runs tr[data-run]")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "data-run"))

      assert ids == Enum.map([failed, running], &Integer.to_string(&1.number))
      assert has_element?(view, "#runs-sort-oldest[aria-checked=true]", "Oldest")

      view |> element("#runs-sort-denials") |> render_click()
      assert_patch(view, runs(scope, "?sort=denials"))
    end
  end

  describe "links that cannot be read in full" do
    # Follows the rewrite, as a browser does, and returns the view on the canonical URL.
    defp follow(conn, path) do
      case live(conn, path) do
        {:ok, view, _html} ->
          {view, path}

        {:error, {:live_redirect, %{to: to}}} ->
          {:ok, view, _html} = live(conn, to)
          {view, to}
      end
    end

    # One test a parameter, each mounting the page thirteen times: the whole of it in one test
    # came near the timeout on a loaded machine.
    for name <-
          ~w(group state system target task runtime host key q since from to denials sort per page run) do
      @name name

      test "no value of #{name} breaks the page, and it ends on the canonical URL", %{
        conn: conn,
        scope: scope
      } do
        started_run(scope, shop())

        bad = [
          <<0>>,
          "a" <> <<0>> <> "b",
          "\e[31m",
          String.duplicate("x", 5000),
          "99999999999999999999999999",
          "-1",
          "2026-02-31",
          "none,none",
          "%",
          "' OR 1=1 --"
        ]

        for value <- bad do
          {view, to} =
            follow(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs?#{%{@name => value}}")

          render_async(view)
          assert has_element?(view, "#runs-filters"), "#{@name}=#{inspect(value)} broke the page"
          refute has_element?(view, "#runs-error")
          assert URI.parse(to).path == "#{workspace_path(scope)}/runs"
        end

        # Lists and maps where a string is expected.
        for shape <- ["#{@name}[]=x", "#{@name}[a]=x", "#{@name}[a][]=x"] do
          {view, to} = follow(conn, "#{workspace_path(scope)}/runs?" <> shape)
          render_async(view)
          assert has_element?(view, "#runs-filters"), "#{shape} broke the page"
          assert to == "#{workspace_path(scope)}/runs"
        end
      end
    end

    test "an old link's grouping and default range are dropped quietly", %{
      conn: conn,
      scope: scope
    } do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, runs(scope, "?group=task&since=all&state=failed"))

      assert to == runs(scope, "?state=failed")
    end

    test "an old link's task is dropped quietly: a task is an ordinary label, no filter", %{
      conn: conn,
      scope: scope
    } do
      run = started_run(scope, Map.put(shop(), "task", "fix-cart"))

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, runs(scope, "?task=fix-cart&state=running"))

      assert to == runs(scope, "?state=running")

      view = open(conn, to)
      assert has_element?(view, row(run))
      refute has_element?(view, "#runs-dropped")
      refute has_element?(view, "#runs-token-task")

      # Typed, `task:` is no qualifier: the words are the free text, which no title holds.
      view |> form("#runs-query", %{"q" => "task:fix-cart"}) |> render_submit()
      assert_patch(view, runs(scope, "?q=task%3Afix-cart&state=running"))
      render_async(view)
      refute has_element?(view, "#runs-dropped")
      refute has_element?(view, "#runs-token-task")
      refute has_element?(view, row(run))
    end

    test "a refused value is said, never silently an unfiltered list", %{conn: conn, scope: scope} do
      started_run(scope, shop())

      assert {:error, {:live_redirect, %{to: to}}} =
               live(
                 conn,
                 ~p"/#{scope.organisation}/#{scope.workspace}/runs?#{%{"runtime" => <<0>>}}"
               )

      assert to == ~p"/#{scope.organisation}/#{scope.workspace}/runs"

      # The rewrite is a patch of the same view in a browser: the notice rides along.
      {:ok, view, _html} = live(conn, runs(scope, "?state=running"))
      render_async(view)
      refute has_element?(view, "#runs-dropped")

      render_patch(
        view,
        ~p"/#{scope.organisation}/#{scope.workspace}/runs?#{%{"host" => String.duplicate("h", 1025), "since" => "90d"}}"
      )

      assert_patch(view, ~p"/#{scope.organisation}/#{scope.workspace}/runs")
      render_async(view)

      assert text(view, "#runs-dropped") ==
               "The link's host, since filters could not be read, so they are not applied."

      # The reader's next change takes the notice away.
      view |> element("#runs-view-denials") |> render_click()
      refute has_element?(view, "#runs-dropped")
    end

    test "a target is its id: an unknown id, another workspace's and an older address are dropped and said",
         %{conn: conn, scope: scope} do
      run = started_run(scope, shop())
      other = Apiary.OrganisationsFixtures.scope_fixture()
      started_run(other, shop())
      dropped = "The link's target filter could not be read, so it is not applied."

      for query <- [
            "?target=tg_0000000000000000",
            "?target=#{tg(other)}",
            "?target=acme%2Fshop",
            "?system=github.example&target=acme%2Fshop",
            "?system=github.example&target=#{tg(scope)}",
            "?system=github.example",
            "?target=github.example%2Facme%2Fshop"
          ] do
        assert {:error, {:live_redirect, %{to: to}}} = live(conn, runs(scope, query))
        assert to == runs(scope), query

        {:ok, view, _html} = live(conn, runs(scope, "?state=running"))
        render_async(view)
        render_patch(view, runs(scope, query))
        assert_patch(view, runs(scope))
        render_async(view)

        assert text(view, "#runs-dropped") == dropped, query
        assert has_element?(view, row(run))
        refute has_element?(view, "#runs-narrowed")
        refute has_element?(view, "#runs-token-target")
      end

      # Among ids the workspace has, the one it has not is dropped and the others kept.
      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, runs(scope, "?target=#{tg(scope)},#{tg(other)}"))

      assert to == runs(scope, "?target=#{tg(scope)}")
    end

    test "bytes that are not text in a target are refused, never raised over", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())
      query = &(workspace_path(scope, "/runs?") <> URI.encode_query(%{"target" => &1}))
      bad = [<<255>>, "tg_" <> <<255, 254>> <> "0123456789abcd", tg(scope) <> "," <> <<192>>]

      # The address is refused before the page, as a request that is not text; the parse
      # reads an id byte by byte all the same (`Apiary.Runs.ListingTest`).
      for value <- bad, do: assert_error_sent(400, fn -> get(conn, query.(value)) end)

      view = open(conn, runs(scope, "?target=#{tg(scope)}"))
      assert has_element?(view, "#runs-narrowed")
    end

    test "a host as long as the column holds is a filter like any other", %{
      conn: conn,
      scope: scope
    } do
      long = String.duplicate("h", 1024)
      run = started_run(scope, shop(), host: long)
      other = started_run(scope, shop())

      view = open(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs?#{%{"host" => long}}")
      assert has_element?(view, row(run))
      refute has_element?(view, row(other))
      refute has_element?(view, "#runs-dropped")
    end
  end

  describe "the rail, and targets and sections at any size" do
    test "the rail lists the targets with their runs under the other filters; one is a link that sets it",
         %{conn: conn, scope: scope} do
      shop_run = started_run(scope, shop(), about: %{"title" => "first-title"})
      started_run(scope, shop(), about: %{"title" => "second-title"})
      api = started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      started_run(scope, %{})
      view = open(conn, runs(scope, "?q=first-title"))

      assert has_element?(view, "nav#runs-rail[aria-label=Repositories]")
      # The rail's headings sit under a heading of its own, so the outline never skips.
      assert has_element?(view, "nav#runs-rail > h2.sr-only", "Repositories")
      assert text(view, "#runs-rail-all") == "All repositories 1"
      assert has_element?(view, "#runs-rail-all[aria-current=true]")

      view = open(conn, scope)
      assert text(view, "#runs-rail-all") == "All repositories 4"
      assert text(view, "#runs-rail-none") == "Unassigned 1"

      shop_link = "#runs-rail-t-#{RunComponents.dom_token({"github.example", "acme/shop"})}"
      assert text(view, shop_link) == "acme/shop 2"

      # A path no other system has is named alone; the address writes the target's id.
      view |> element(shop_link) |> render_click()
      assert_patch(view, runs(scope, "?target=#{tg(scope)}"))
      render_async(view)
      assert has_element?(view, row(shop_run))
      refute has_element?(view, row(api))
      assert has_element?(view, "#{shop_link}[aria-current=true]")
      # The rail counts under every filter but the target: the others are still there.
      assert text(view, "#runs-rail-all") == "All repositories 4"
    end

    test "the pinned targets lead the rail, under Pinned; the rest are the most runs", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())
      started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      :ok = Apiary.Targets.pin(scope, Apiary.Targets.get(scope, "github.example", "acme/api"))

      view = open(conn, scope)
      render_async(view)

      api = "#runs-rail-t-#{RunComponents.dom_token({"github.example", "acme/api"})}"
      assert has_element?(view, "#runs-rail h3", "Pinned")
      assert has_element?(view, "#runs-rail h3", "Most runs")
      assert text(view, api) == "acme/api 1"

      [first_heading | _] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#runs-rail h3")
        |> Enum.map(&LazyHTML.text/1)

      assert String.trim(first_heading) == "Pinned"
    end

    test "the rail searches on the server and shows twenty, then more", %{
      conn: conn,
      scope: scope
    } do
      for n <- 1..23 do
        started_run(scope, %{"forge" => "github.example", "repository" => "acme/r#{n}"})
      end

      view = open(conn, scope)

      rows = fn ->
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#runs-rail a[id^='runs-rail-t-']")
        |> Enum.count()
      end

      assert rows.() == 20
      assert text(view, "#runs-rail-more") == "3 more"

      view |> element("#runs-rail-more") |> render_click()
      render_async(view)
      assert rows.() == 23
      refute has_element?(view, "#runs-rail-more")

      view |> form("#runs-rail-search", %{"q" => "R2"}) |> render_change()
      render_async(view)
      # acme/r2, r20 to r23.
      assert rows.() == 5
      assert has_element?(view, "#runs-rail", "Matches")

      view |> form("#runs-rail-search", %{"q" => "nothing"}) |> render_change()
      render_async(view)
      assert has_element?(view, "#runs-rail", "No repository matches.")
    end

    test "a system with a colon filters and reads back", %{conn: conn, scope: scope} do
      run = started_run(scope, %{"forge" => "git.example:8443", "repository" => "acme/shop"})
      other = started_run(scope, shop())
      view = open(conn, scope)

      value = tg(scope, "git.example:8443")
      view |> form("#filter-target-form") |> render_change(%{"target" => value})
      assert_patch(view, runs(scope, "?target=#{value}"))

      render_async(view)

      assert has_element?(view, row(run))
      refute has_element?(view, row(other))
      assert token(view, "target") == "repo:git.example:8443/acme/shop"
    end

    test "a long section shows fifty values, says so, shows more and narrows on the server", %{
      conn: conn,
      scope: scope
    } do
      for n <- 1..60 do
        run_fixture(scope, %{state: "running", host: "host-#{n}", started_at: DateTime.utc_now()})
      end

      view = open(conn, scope)
      assert text(view, "#filter-host-more") == "Showing 50 of 60: type to narrow"

      view |> element("#filter-host-show-more") |> render_click()
      render_async(view)
      refute has_element?(view, "#filter-host-more")
      refute has_element?(view, "#filter-host-show-more")

      view |> form("#filter-host-narrow") |> render_change(%{"q" => "host-6"})
      render_async(view)
      assert text(view, "#filter-host-form") == "host-6 1 host-60 1"

      view |> form("#filter-host-narrow") |> render_change(%{"q" => "%"})
      render_async(view)
      assert text(view, "#filter-host-form") == "Nothing matches"
    end
  end

  describe "narrowed to a target (the narrowing ruling)" do
    # The page of acme/shop, or a tab of it, by its public id: the target on `system`,
    # github.example unless given.
    defp target_page(scope, system \\ nil, rest \\ []) do
      tab = if rest == [], do: "", else: "/" <> Enum.join(rest, "/")
      target_page_path(scope, system || "github.example", "acme/shop", tab)
    end

    defp href(view, selector, href), do: has_element?(view, ~s(#{selector}[href="#{href}"]))

    # Every entry of the sidebar but Runs and Network access leads plainly, and so do
    # those two on a list that is not narrowed to a target.
    defp plain_sidebar?(view, scope, carried \\ false) do
      plain =
        [overview: "", targets: "/targets", nodes: "/machines", settings: "/settings"] ++
          if(Apiary.Features.on?(:security), do: [policy: "/policy"], else: []) ++
          if(carried, do: [], else: [runs: "/runs", network: "/network"])

      Enum.all?(plain, fn {key, path} ->
        href(view, "#nav-#{key}", workspace_path(scope, path))
      end)
    end

    @tag needs: :security
    test "the line leads to no policy where the policy is hidden from the reader",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      :ok = Apiary.EditionStubs.HidesNamed.put([:security])
      view = open(conn, runs(scope, "?target=#{tg(scope)}"))

      assert has_element?(view, "#runs-narrowed-network")
      refute has_element?(view, "#runs-narrowed-policy")
    end

    @tag :feature_sets
    test "the line says so, leads to the target, its Network access and its policy, and back to every run",
         %{conn: conn, scope: scope} do
      shop_run = started_run(scope, shop())
      api = started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      view = open(conn, runs(scope, "?target=#{tg(scope)}"))

      assert has_element?(view, row(shop_run))
      refute has_element?(view, row(api))
      assert has_element?(view, "#page-header #runs-narrowed")
      assert text(view, "#runs-narrowed-what") == "Showing the runs of acme/shop only."
      assert href(view, "a#runs-narrowed-name", target_page(scope))

      assert href(
               view,
               "#runs-narrowed-network",
               workspace_path(scope, "/network?target=#{tg(scope)}")
             )

      assert text(view, "#runs-narrowed-network") == "Network access"

      # Out of the sentence, each link is named by it.
      assert has_element?(
               view,
               ~s(#runs-narrowed-network[aria-label="Network access, narrowed to acme/shop"])
             )

      if Apiary.Features.on?(:security) do
        assert href(view, "#runs-narrowed-policy", target_page(scope, nil, ["policy"]))
        assert text(view, "#runs-narrowed-policy") == "Its policy"
        assert has_element?(view, "#runs-narrowed-policy[aria-describedby=runs-narrowed-what]")
      else
        refute has_element?(view, "#runs-narrowed-policy")
      end

      assert href(view, "#runs-narrowed-all", runs(scope))
      assert text(view, "#runs-narrowed-all") == "Show all runs"
      assert has_element?(view, "#runs-narrowed-all[aria-describedby=runs-narrowed-what]")

      # Its links differ from the text by more than their hue, and when "Show all runs"
      # takes the line away, focus goes from it to the page's title.
      assert has_element?(view, "#runs-narrowed a.q-link")
      assert has_element?(view, "#runs-narrowed[phx-remove]")
      assert has_element?(view, "#page-header-title[tabindex='-1']")

      # The sidebar's Runs and Network access carry the target; nothing else does.
      assert href(view, "#nav-network", workspace_path(scope, "/network?target=#{tg(scope)}"))
      assert href(view, "#nav-runs", workspace_path(scope, "/runs?target=#{tg(scope)}"))

      assert has_element?(
               view,
               ~s(#nav-network[aria-label="Network access, narrowed to acme/shop"])
             )

      assert plain_sidebar?(view, scope, true)

      # The existing parts stay, in the software domain's words.
      assert token(view, "target") == "repo:acme/shop"
      assert text(view, "#runs-rail-all") =~ "All repositories"
    end

    @tag :feature_sets
    test "a list not narrowed has no line, and its sidebar leads plainly", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())

      for query <- ["", "?state=failed", "?target=none"] do
        view = open(conn, runs(scope, query))
        refute has_element?(view, "#runs-narrowed")
        assert plain_sidebar?(view, scope), query
      end
    end

    test "only the target carries: the state stays on Runs, and Show all runs keeps it", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())
      view = open(conn, runs(scope, "?state=failed&target=#{tg(scope)}"))

      assert href(view, "#nav-network", workspace_path(scope, "/network?target=#{tg(scope)}"))
      assert href(view, "#nav-runs", workspace_path(scope, "/runs?target=#{tg(scope)}"))

      assert href(
               view,
               "#runs-narrowed-network",
               workspace_path(scope, "/network?target=#{tg(scope)}")
             )

      assert href(view, "#runs-narrowed-all", runs(scope, "?state=failed"))
    end

    @tag :feature_sets
    test "the system is carried only where two systems share the path", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())
      started_run(scope, shop("gitlab.example"))
      gitlab = tg(scope, "gitlab.example")
      view = open(conn, runs(scope, "?target=#{gitlab}"))
      carried = workspace_path(scope, "/network?target=#{gitlab}")

      # The system is a faint part of the name, before its path.
      assert view |> text("#runs-narrowed-what") |> String.replace(" / ", "/") ==
               "Showing the runs of gitlab.example/acme/shop only."

      assert href(view, "a#runs-narrowed-name", target_page(scope, "gitlab.example"))

      if Apiary.Features.on?(:security),
        do:
          assert(
            href(view, "#runs-narrowed-policy", target_page(scope, "gitlab.example", ["policy"]))
          )

      assert href(view, "#runs-narrowed-network", carried)
      assert href(view, "#nav-network", carried)

      assert has_element?(
               view,
               ~s(#runs-narrowed-network[aria-label="Network access, narrowed to gitlab.example/acme/shop"])
             )
    end

    test "the line of one path on two systems names each system cleaned, linking by its id",
         %{conn: conn, scope: scope} do
      path = "acme/\u202Eshop"
      one = "git\u202E.example"
      two = "lab.example\u200B"
      started_run(scope, %{"forge" => one, "repository" => path})
      started_run(scope, %{"forge" => two, "repository" => path})
      first = tg(scope, one, path)
      second = tg(scope, two, path)
      view = open(conn, runs(scope, "?target=#{first},#{second}"))

      what = view |> text("#runs-narrowed-what") |> String.replace(" .", ".")
      assert what == "Showing acme/shop only, on git.example and lab.example."
      refute view |> element("#runs-narrowed-what") |> render() =~ ~r/[\x{202E}\x{200B}]/u

      # Each system leads to the runs of its target, by its id as given.
      for id <- [first, second],
          do:
            assert(
              href(
                view,
                "#runs-narrowed-what a[data-phx-link=patch]",
                runs(scope, "?target=#{id}")
              )
            )
    end

    test "the targets of one path on two systems, named together, cover both, and name each system's runs",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      started_run(scope, shop("gitlab.example"))
      first = tg(scope)
      gitlab = tg(scope, "gitlab.example")
      # The ids in any order: the systems are named in theirs.
      view = open(conn, runs(scope, "?state=failed&target=#{gitlab},#{first}"))

      # The words of the sentence, a link's full stop after it.
      what = fn -> view |> text("#runs-narrowed-what") |> String.replace(" .", ".") end
      assert what.() == "Showing acme/shop only, on github.example and gitlab.example."
      assert token(view, "target") == "repo:acme/shop"

      # Each system leads to the runs of its target, the other filters kept.
      for id <- [first, gitlab] do
        assert href(
                 view,
                 "#runs-narrowed-what a[data-phx-link=patch]",
                 runs(scope, "?state=failed&target=#{id}")
               ),
               id
      end

      # No one target: no name to lead to, no one policy.
      refute has_element?(view, "a#runs-narrowed-name")
      refute has_element?(view, "#runs-narrowed-policy")
      refute has_element?(view, "#runs-rail [aria-current=true]")

      # The targets are carried as they were given.
      both = workspace_path(scope, "/network?target=#{gitlab}%2C#{first}")
      assert href(view, "#runs-narrowed-network", both)
      assert href(view, "#nav-network", both)

      # Three systems: "a, b, and c".
      started_run(scope, shop("codeberg.example"))

      view =
        open(conn, runs(scope, "?target=#{first},#{gitlab},#{tg(scope, "codeberg.example")}"))

      assert view |> text("#runs-narrowed-what") |> String.replace(~r/ ([.,])/, "\\1") ==
               "Showing acme/shop only, on codeberg.example, github.example, and gitlab.example."

      # Following one narrows to its target.
      view
      |> element("#runs-narrowed-what a[href='#{runs(scope, "?target=#{gitlab}")}']")
      |> render_click()

      assert_patch(view, runs(scope, "?target=#{gitlab}"))
      render_async(view)

      assert view |> text("#runs-narrowed-what") |> String.replace(" / ", "/") ==
               "Showing the runs of gitlab.example/acme/shop only."
    end

    @tag :feature_sets
    test "targets on different paths, named together, have no line: the token names them", %{
      conn: conn,
      scope: scope
    } do
      shop_run = started_run(scope, shop())
      api_run = started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      other_run = started_run(scope, %{"forge" => "github.example", "repository" => "acme/web"})
      api = tg(scope, "github.example", "acme/api")
      view = open(conn, runs(scope, "?target=#{api},#{tg(scope)}"))

      assert has_element?(view, row(shop_run))
      assert has_element?(view, row(api_run))
      refute has_element?(view, row(other_run))
      refute has_element?(view, "#runs-narrowed")
      assert token(view, "target") == "repo:acme/api,acme/shop"
      assert plain_sidebar?(view, scope)
    end

    @tag :feature_sets
    test "the line is whole from the first render, before the list lands", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())
      started_run(scope, shop("gitlab.example"))

      {:ok, _view, html} = live(conn, runs(scope, "?target=#{tg(scope, "gitlab.example")}"))
      first = LazyHTML.from_document(html)

      attribute = fn selector ->
        first |> LazyHTML.query(selector) |> LazyHTML.attribute("href") |> List.first()
      end

      # The list is still its skeleton; the line, its links and the carry are not.
      assert html =~ "runs-loading"
      assert attribute.("a#runs-narrowed-name") == target_page(scope, "gitlab.example")

      assert attribute.("#nav-network") ==
               workspace_path(scope, "/network?target=#{tg(scope, "gitlab.example")}")

      if Apiary.Features.on?(:security),
        do:
          assert(
            attribute.("#runs-narrowed-policy") ==
              target_page(scope, "gitlab.example", ["policy"])
          )
    end

    @tag :feature_sets
    test "a patch to another target names it at once, and an unknown id is dropped and said", %{
      conn: conn,
      scope: scope
    } do
      started_run(scope, shop())
      started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      api = tg(scope, "github.example", "acme/api")
      view = open(conn, runs(scope, "?target=#{tg(scope)}"))
      assert href(view, "a#runs-narrowed-name", target_page(scope))

      render_patch(view, runs(scope, "?target=#{api}"))
      assert text(view, "#runs-narrowed-what") == "Showing the runs of acme/api only."

      assert href(
               view,
               "a#runs-narrowed-name",
               target_page_path(scope, "github.example", "acme/api")
             )

      if Apiary.Features.on?(:security),
        do:
          assert(
            href(
              view,
              "#runs-narrowed-policy",
              target_page_path(scope, "github.example", "acme/api", "/policy")
            )
          )

      assert href(view, "#nav-network", workspace_path(scope, "/network?target=#{api}"))

      render_patch(view, runs(scope, "?target=tg_0000000000000000"))
      assert_patch(view, runs(scope))
      render_async(view)

      assert text(view, "#runs-dropped") ==
               "The link's target filter could not be read, so it is not applied."

      refute has_element?(view, "#runs-narrowed")
      assert plain_sidebar?(view, scope)
    end

    test "the rail, the Filter menu and a typed repo: name the target as the line does and write its id",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      started_run(scope, %{"forge" => "github.example", "repository" => "acme/api"})
      shop_id = tg(scope)
      api_id = tg(scope, "github.example", "acme/api")
      shop_link = "#runs-rail-t-#{RunComponents.dom_token({"github.example", "acme/shop"})}"
      view = open(conn, runs(scope, "?target=#{shop_id}"))

      # The rail marks the target, named by its path alone, and writes its id.
      assert has_element?(view, "#{shop_link}[aria-current=true]")
      refute has_element?(view, "#runs-rail-all[aria-current]")
      assert href(view, shop_link, runs(scope, "?target=#{shop_id}"))
      assert text(view, shop_link) == "acme/shop 1"

      # The Filter menu holds it once, chosen, by its id.
      options =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#filter-target-form input[name=target]")

      values = LazyHTML.attribute(options, "value")
      assert Enum.count(values, &(&1 == shop_id)) == 1
      assert text(view, "#runs-filter-value-target") == "acme/shop"

      assert has_element?(
               view,
               ~s(#filter-target-form input[name=target][value='#{shop_id}'][checked])
             )

      # Choosing in the menu writes the id.
      view |> form("#filter-target-form") |> render_change(%{"target" => api_id})
      assert_patch(view, runs(scope, "?target=#{api_id}"))

      # And so does typing it: its path, with or without its system, or its id.
      for typed <- [
            "repo:acme/shop",
            "repo:github.example/acme/shop",
            "target:ACME/shop",
            "repo:#{shop_id}"
          ] do
        render_patch(view, runs(scope, "?target=#{api_id}"))
        view |> form("#runs-query", %{"q" => typed}) |> render_submit()
        assert_patch(view, runs(scope, "?target=#{shop_id}"))
      end

      # A name that names no target is search text: read, it matches no run, and the line
      # and the token name it as typed. It stays in the query, never in `target`.
      view |> form("#runs-query", %{"q" => "repo:acme/nowhere"}) |> render_submit()
      nowhere = "?q=target%3Aacme%2Fnowhere"
      assert_patch(view, runs(scope, nowhere))
      render_async(view)

      refute has_element?(view, "#runs-dropped")
      assert text(view, "#runs-narrowed-what") == "Showing the runs of acme/nowhere only."
      refute has_element?(view, "a#runs-narrowed-name")
      refute has_element?(view, "#runs-narrowed-policy")
      assert token(view, "target") == "repo:acme/nowhere"
      assert text(view, "#runs-filter-value-target") == "acme/nowhere"

      # The query field holds the free text alone, none here.
      value =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#runs-query-input")
        |> LazyHTML.attribute("value")

      assert value in [[], [nil], [""]]

      refute has_element?(view, "#runs-rail [aria-current=true]")
      assert href(view, "#runs-narrowed-network", workspace_path(scope, "/network" <> nowhere))
      assert href(view, "#nav-network", workspace_path(scope, "/network" <> nowhere))
      assert href(view, "#runs-narrowed-all", runs(scope))
      assert has_element?(view, "h2", "No runs match these filters")

      # The address alone gives the same view, and free text typed beside it is kept.
      view = open(conn, runs(scope, nowhere))
      assert text(view, "#runs-narrowed-what") == "Showing the runs of acme/nowhere only."
      view |> form("#runs-query", %{"q" => "fix"}) |> render_submit()
      assert_patch(view, runs(scope, "?q=target%3Aacme%2Fnowhere+fix"))
      view |> element("#runs-token-target a") |> render_click()
      assert_patch(view, runs(scope, "?q=fix"))

      # Where the path is shared, every one of them names the system.
      started_run(scope, shop("gitlab.example"))
      gitlab_id = tg(scope, "gitlab.example")
      view = open(conn, runs(scope, "?target=#{gitlab_id}"))
      gitlab_link = "#runs-rail-t-#{RunComponents.dom_token({"gitlab.example", "acme/shop"})}"
      assert has_element?(view, "#{gitlab_link}[aria-current=true]")
      assert href(view, shop_link, runs(scope, "?target=#{shop_id}"))
      assert token(view, "target") == "repo:gitlab.example/acme/shop"

      view |> form("#runs-query", %{"q" => "repo:github.example/acme/shop"}) |> render_submit()
      assert_patch(view, runs(scope, "?target=#{shop_id}"))

      # The path alone is each of its targets.
      view |> form("#runs-query", %{"q" => "repo:acme/shop"}) |> render_submit()
      assert_patch(view, runs(scope, "?target=#{shop_id}%2C#{gitlab_id}"))
    end

    test "a target chosen in the Filter menu takes the place of a typed name, and the free text stays",
         %{conn: conn, scope: scope} do
      shop_run = started_run(scope, shop(), about: %{"title" => "fix the build"})
      loose = started_run(scope, %{}, about: %{"title" => "fix the docs"})
      shop_id = tg(scope)
      shown = %{shop_id => shop_run, "none" => loose}

      for {typed, kept} <- [{"+fix", "q=fix&"}, {"", ""}], value <- [shop_id, "none"] do
        view = open(conn, runs(scope, "?q=target%3Aacme%2Fnowhere" <> typed))
        view |> form("#filter-target-form") |> render_change(%{"target" => value})
        assert_patch(view, runs(scope, "?" <> kept <> "target=#{value}"))
        render_async(view)

        refute render(view) =~ "nowhere"
        assert has_element?(view, row(shown[value]))
      end
    end

    test "with many targets, the chosen one missing from the rail comes first, with its count",
         %{conn: conn, scope: scope} do
      for n <- 1..21 do
        started_run(scope, %{"forge" => "github.example", "repository" => "acme/r#{n}"})
        started_run(scope, %{"forge" => "github.example", "repository" => "acme/r#{n}"})
      end

      started_run(scope, %{"forge" => "github.example", "repository" => "acme/quiet"})
      quiet = "#runs-rail-t-#{RunComponents.dom_token({"github.example", "acme/quiet"})}"

      view = open(conn, scope)
      refute has_element?(view, quiet)
      assert text(view, "#runs-rail-more") == "2 more"

      view = open(conn, runs(scope, "?target=#{tg(scope, "github.example", "acme/quiet")}"))
      assert text(view, quiet) == "acme/quiet 1"
      assert has_element?(view, "#{quiet}[aria-current=true]")

      # Right under every run, before the busiest; one fewer behind the button.
      [_all, first | _] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#runs-rail a")
        |> LazyHTML.attribute("id")

      assert "##{first}" == quiet
      assert text(view, "#runs-rail-more") == "1 more"
    end

    @tag :feature_sets
    test "Show all runs, the token's ×, the rail's All targets and Clear each drop the target, in a new history entry",
         %{conn: conn, scope: scope} do
      started_run(scope, shop())
      narrowed = runs(scope, "?state=failed&target=#{tg(scope)}")

      for {selector, to} <- [
            {"#runs-narrowed-all", runs(scope, "?state=failed")},
            {"#runs-token-target a", runs(scope, "?state=failed")},
            {"#runs-rail-all", runs(scope, "?state=failed")},
            {"#runs-tokens-clear", runs(scope)}
          ] do
        view = open(conn, narrowed)
        assert has_element?(view, "#{selector}[data-phx-link=patch][data-phx-link-state=push]")
        view |> element(selector) |> render_click()
        assert_patch(view, to)
        render_async(view)

        refute has_element?(view, "#runs-narrowed"), selector
        assert plain_sidebar?(view, scope), selector
      end
    end
  end

  describe "the preview from 1920 px" do
    setup %{scope: scope} do
      %{
        older:
          started_run(scope, shop(),
            about: %{"title" => "older"},
            ago: 300,
            egress: [%{"decision" => "denied", "rule" => "", "host" => "files.cdn.example"}],
            exit: %{"state" => "failed", "exit_code" => 1, "duration_ms" => 12_000}
          ),
        newer: started_run(scope, shop(), about: %{"title" => "newer"}, ago: 100)
      }
    end

    test "a log line as a page shows a text a run sent", %{
      conn: conn,
      older: older,
      scope: scope
    } do
      # A bidirectional override and a C1 control, which the log's plain lines keep.
      log = %{"stream" => "stdout", "bytes" => Base.encode64("ok \u202Edone\u0085 here\n")}
      event_fixture(older, 60, "run.log", log)
      {:ok, _} = Projector.project(older)

      view = open(conn, runs(scope, "?run=#{older.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert text(view, "#runs-preview-log") == "ok done\uFFFD here"
      refute view |> element("#runs-preview-log") |> render() =~ "\u202E"
    end

    test "a ?run= with the run's rn_ id is patched to its number; one of no run is dropped",
         %{conn: conn, older: older, scope: scope} do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, runs(scope, "?run=#{older.public_id}"))

      assert to == runs(scope, "?run=#{older.number}")

      other = started_run(scope_fixture(), shop(), about: %{"title" => "theirs"}, ago: 50)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, runs(scope, "?run=#{other.public_id}"))

      assert to == runs(scope)
    end

    test "below 1920 px there is none, and a row is its link", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      refute has_element?(view, "#runs-preview")
      render_hook(view, "viewport", %{"wide" => false})
      refute has_element?(view, "#runs-preview")
      refute has_element?(view, "#runs tr[aria-current]")
    end

    test "the first row is chosen until the reader chooses one; the choice is the URL", %{
      conn: conn,
      newer: newer,
      older: older,
      scope: scope
    } do
      log = %{"stream" => "stdout", "bytes" => Base.encode64("\e[32m✓\e[0m tests pass\nbye\n")}
      event_fixture(older, 60, "run.log", log)
      {:ok, _} = Projector.project(older)

      view = open(conn, scope)
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert has_element?(view, "#{row(newer)}[aria-current=true]")
      assert has_element?(view, "#runs-preview h2", "Run #{newer.number}")
      assert has_element?(view, "#runs-preview-log", "No log recorded.")

      render_hook(view, "select", %{"id" => Integer.to_string(older.number)})
      assert_patch(view, runs(scope, "?run=#{older.number}"))
      render_async(view)

      assert has_element?(view, "#{row(older)}[aria-current=true]")
      refute has_element?(view, "#{row(newer)}[aria-current]")
      assert has_element?(view, "#runs-preview .q-st-failed", "Failed")
      assert has_element?(view, "#runs-preview .q-st-code", "exit 1")
      assert text(view, "#runs-preview-log") == "✓ tests pass bye"

      assert has_element?(
               view,
               "#runs-preview a[href='#{workspace_path(scope)}/runs/#{older.number}/terminal']",
               "Full log"
             )

      assert text(view, "#runs-preview-denials") =~ "1 files.cdn.example"
      assert has_element?(view, "#runs-preview-denials .q-pv-dest", "files.cdn.example:443")

      assert has_element?(
               view,
               "#runs-preview-open[href='#{workspace_path(scope)}/runs/#{older.number}']"
             )

      # Enter, or a second click, opens the run.
      render_hook(view, "open", %{"id" => Integer.to_string(older.number)})
      assert_redirect(view, "#{workspace_path(scope)}/runs/#{older.number}")
    end

    test "a run stopped where it was started is Cancelled in its row, and interrupted in the preview, whatever its exit",
         %{conn: conn, scope: scope} do
      for exit <- [
            %{"exit_code" => 0},
            %{"exit_code" => 130},
            %{"exit_code" => 130, "signal" => "SIGINT"},
            %{"exit_code" => -1, "signal" => "SIGTERM"}
          ] do
        data =
          Map.merge(
            %{"state" => "cancelled", "reason" => "interrupted", "duration_ms" => 12_000},
            exit
          )

        run = started_run(scope, shop(), about: %{"title" => "stopped here"}, exit: data)
        view = open(conn, runs(scope, "?run=#{run.number}"))
        render_hook(view, "viewport", %{"wide" => true})
        render_async(view)
        case_ = inspect(exit)

        assert text(view, "#{row(run)} .q-rl-st") == "Cancelled", case_
        assert has_element?(view, "#{row(run)} .q-st-cancelled"), case_
        refute has_element?(view, "#{row(run)} .q-st-code"), case_

        assert has_element?(view, "#runs-preview .q-st-cancelled", "Cancelled"), case_
        assert text(view, "#runs-preview .q-st-code") == "interrupted", case_
        refute text(view, "#runs-preview .q-pv-h") =~ ~r/exit|SIG|Completed/, case_
      end
    end

    test "a run its starter released is Cancelled in its row, and released by its starter in the preview",
         %{conn: conn, scope: scope} do
      run = started_run(scope, shop(), about: %{"title" => "released"})

      # As the release writes it (`Apiary.Dispatches.RunEnd`): cancelled, no outcome.
      run =
        run
        |> Ecto.Changeset.change(
          state: "cancelled",
          reason: "released",
          released_at: DateTime.utc_now()
        )
        |> Repo.update!()

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert text(view, "#{row(run)} .q-rl-st") == "Cancelled"
      assert has_element?(view, "#runs-preview .q-st-cancelled", "Cancelled")
      assert text(view, "#runs-preview .q-st-code") == "the starter released it"
    end

    test "a reader who may read the log sees its new lines as the run changes",
         %{conn: conn, older: older, scope: scope} do
      log = %{"stream" => "stdout", "bytes" => Base.encode64("first line\n")}
      event_fixture(older, 60, "run.log", log)
      {:ok, _} = Projector.project(older)

      view = open(conn, runs(scope, "?run=#{older.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)
      assert text(view, "#runs-preview-log") == "first line"

      log = %{"stream" => "stdout", "bytes" => Base.encode64("second line\n")}
      event_fixture(older, 61, "run.log", log)
      {:ok, _} = Projector.project(older)
      render_async(view)

      assert text(view, "#runs-preview-log") == "first line second line"
    end

    test "a host the wall refused for its form: in the preview marked, in a <bdi>", %{
      conn: conn,
      scope: scope
    } do
      host = "Files\u202E.CDN\u200B.example."

      run =
        started_run(scope, shop(),
          about: %{"title" => "refused"},
          egress: [%{"decision" => "denied", "rule" => "wall:host-form", "host" => host}]
        )

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      marked = "Files\uFFFD.CDN\uFFFD.example."
      assert has_element?(view, "#runs-preview-denials .q-pv-dest > bdi", marked)

      outside =
        view
        |> element("#runs-preview-denials")
        |> render()
        |> String.replace(~r{<bdi[^>]*>.*?</bdi>}s, "")
        |> String.replace(~r{<[^>]*>}, " ")

      refute outside =~ "\u202E"
    end

    test "a denied request to the run API: in the preview the instance's host, no port", %{
      conn: conn,
      scope: scope
    } do
      run =
        started_run(scope, shop(),
          about: %{"title" => "refused"},
          egress: [
            %{
              "decision" => "denied",
              "rule" => "wall:run-api",
              "host" => "run-api.qory.invalid",
              "port" => 80,
              "method" => "HTTP",
              "request_method" => "POST",
              "path" => "outside"
            }
          ]
        )

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      dest = view |> element("#runs-preview-denials .q-pv-dest") |> render()
      assert dest |> LazyHTML.from_fragment() |> LazyHTML.text() == Apiary.Instance.host()
    end

    test "a denied host is isolated in the preview, so a bidi override reorders nothing", %{
      conn: conn,
      scope: scope
    } do
      host = "evil\u202Elpmaxe.<script>"

      run =
        started_run(scope, shop(),
          about: %{"title" => "bidi"},
          egress: [%{"decision" => "denied", "rule" => "", "host" => host}]
        )

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      # The preview drops the override (`Apiary.ExternalText.line/1`), and isolates the
      # rest.
      shown = "evillpmaxe.<script>"
      assert has_element?(view, "#runs-preview-denials .q-pv-dest > bdi", shown)
      assert render(view) =~ "evillpmaxe.&lt;script&gt;</bdi>:443"
      refute render(view) =~ "\u202E"
      refute render(view) =~ "elpmaxe.<script>"
    end

    test "a run with runtime events shows the Transcript's last lines as the run page draws them, with no button and no raw JSON",
         %{conn: conn, scope: scope} do
      run = transcript_run(scope, runtime_record())
      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert has_element?(view, "#runs-preview .q-pv-bar", "Terminal, last lines")

      assert has_element?(
               view,
               "#runs-preview-log .q-tr #runs-preview-e-7.q-tr-prompt",
               "/harness:hello"
             )

      assert has_element?(view, "#runs-preview-e-10.q-tr-tool", "Skill")
      assert has_element?(view, "#runs-preview-e-10 .q-tr-ln", "Launching skill: harness:greet")
      assert has_element?(view, "#runs-preview-e-15 .q-tr-warn", "Denied: Quoted text")
      assert has_element?(view, "#runs-preview-e-17 .q-tr-think", "Thinking")
      assert has_element?(view, "#runs-preview-e-18 .q-tr-md h3, #runs-preview-e-18 .q-tr-md h2")

      assert has_element?(
               view,
               "#runs-preview-e-20.q-tr-result",
               "success · 6 turns · 14 s · $0.09"
             )

      # Texts are there, so a turn's end is not a line, as on the run page.
      refute has_element?(view, "#runs-preview-e-19")

      # Thinking is its line alone, closed; no line has a button or a link to Raw.
      refute has_element?(view, "#runs-preview-e-17 details")
      refute has_element?(view, "#runs-preview-e-17 summary")
      refute has_element?(view, "#runs-preview-log button")
      refute has_element?(view, "#runs-preview-log [data-raw-line]")

      # The log's raw lines are neither read nor shown.
      refute view |> element("#runs-preview") |> render() =~ "&quot;type&quot;"
      refute has_element?(view, "#runs-preview pre")
      assert preview_lines(view) == []

      assert has_element?(
               view,
               "#runs-preview a[href='#{workspace_path(scope)}/runs/#{run.number}/terminal']",
               "Full log"
             )
    end

    test "the call a failed run ended on has its mark, and one it went on from has none",
         %{conn: conn, scope: scope} do
      failed = fn sequence, id ->
        [
          {sequence, "runtime.tool_started", %{"tool" => "Read", "tool_use_id" => id}},
          {sequence + 1, "runtime.tool_failed",
           %{"tool" => "Read", "tool_use_id" => id, "error" => "No such file."}}
        ]
      end

      events = [{1, "run.started", started_data()}] ++ failed.(2, "a") ++ failed.(4, "b")

      for {state, code, ended} <- [{"failed", 1, "failed"}, {"succeeded", 0, "finished"}] do
        exited = {6, "run.exited", %{"state" => state, "exit_code" => code, "duration_ms" => 9}}
        run = transcript_run(scope, events ++ [exited])
        view = open(conn, runs(scope, "?run=#{run.number}"))
        render_hook(view, "viewport", %{"wide" => true})
        render_async(view)

        assert has_element?(view, "#runs-preview-e-2 .q-tr-dot.q-tr-finished")
        refute has_element?(view, "#runs-preview-e-2 .q-tr-bad")
        assert has_element?(view, "#runs-preview-e-4 .q-tr-dot.q-tr-#{ended}")
        assert has_element?(view, "#runs-preview-e-4 .q-tr-bad") == (state == "failed")
      end
    end

    test "the preview shows the Transcript's last 30 lines, a result's first 3 lines and no fold, and follows the run",
         %{conn: conn, scope: scope} do
      prompts =
        for n <- 1..34,
            do:
              {2 + n, "runtime.prompt_submitted", %{"session_id" => "s", "prompt" => "step #{n}"}}

      result = Enum.map_join(1..5, "\n", &"line #{&1}")

      run =
        transcript_run(
          scope,
          [{1, "run.started", started_data()}, {2, "session.started", session_started_data()}] ++
            prompts ++
            [
              {40, "runtime.tool_started",
               %{"session_id" => "s", "tool" => "Bash", "tool_use_id" => "a", "input" => %{}}},
              {41, "runtime.tool_result",
               %{"session_id" => "s", "tool_use_id" => "a", "content" => result}},
              {42, "run.log",
               %{"stream" => "stdout", "bytes" => Base.encode64(~s({"type":"x"}\n))}}
            ]
        )

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      # 29 prompts and the tool call: steps 6 to 34.
      assert view |> element("#runs-preview-log") |> render() |> count_items() == 30
      refute has_element?(view, "#runs-preview-e-7")
      assert has_element?(view, "#runs-preview-e-8.q-tr-prompt", "step 6")
      assert has_element?(view, "#runs-preview-e-36.q-tr-prompt", "step 34")

      assert has_element?(view, "#runs-preview-e-40 .q-tr-ln", "line 3")
      refute has_element?(view, "#runs-preview-e-40 .q-tr-ln", "line 4")
      refute has_element?(view, "#runs-preview-e-40 .q-tr-fold")
      refute has_element?(view, "#runs-preview-log button")
      refute has_element?(view, "#runs-preview-log", "2 more lines")
      refute has_element?(view, "#runs-preview-log", "earlier event")

      # A line the run adds shows as the run changes, the oldest leaves.
      event_fixture(run, 43, "runtime.prompt_submitted", %{
        "session_id" => "s",
        "prompt" => "step 35"
      })

      {:ok, _} = Projector.project(run)
      render_async(view)

      assert has_element?(view, "#runs-preview-e-43.q-tr-prompt", "step 35")
      refute has_element?(view, "#runs-preview-e-8")
    end

    test "a pseudo-terminal's run, which the run page opens in Raw, shows the log's last lines as plain text",
         %{conn: conn, scope: scope} do
      run =
        transcript_run(scope, [
          {1, "run.started", started_data()},
          {2, "session.started", session_started_data()},
          {3, "runtime.prompt_submitted", %{"session_id" => "s", "prompt" => "/harness:hello"}},
          {4, "run.log", %{"stream" => "terminal", "bytes" => Base.encode64("on the screen\n")}}
        ])

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert text(view, "#runs-preview-log") == "on the screen"
      refute has_element?(view, "#runs-preview .q-tr")
    end

    test "a pruned log leaves the Transcript's last lines, as the run page shows them",
         %{conn: conn, scope: scope} do
      run = transcript_run(scope, runtime_record())
      Repo.delete_all(from l in Apiary.Runs.LogChunk, where: l.run_id == ^run.id)

      {1, _} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^run.id),
          set: [log_pruned_at: DateTime.utc_now()]
        )

      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert has_element?(view, "#runs-preview-e-7.q-tr-prompt", "/harness:hello")
      refute has_element?(view, "#runs-preview-log", "The log was pruned.")
    end

    test "a reader who may not read the log is shown no Transcript, and none is read",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.NoLog)
      run = transcript_run(scope, runtime_record())
      view = open(conn, runs(scope, "?run=#{run.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert has_element?(view, "#runs-preview h2", "Run #{run.number}")
      refute has_element?(view, "#runs-preview .q-pv-term")
      refute has_element?(view, "#runs-preview .q-tr")
      refute render(view) =~ "harness:hello"
      %{socket: socket} = :sys.get_state(view.pid)
      assert socket.assigns.preview.transcript == []
    end

    test "a reader who may not read the log (run.read_log) is shown none of it, nor Full log, and none is read",
         %{conn: conn, older: older, scope: scope} do
      # `run.read_log` refused whoever asks (`Apiary.EditionStubs.NoLog`).
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.NoLog)
      log = %{"stream" => "stdout", "bytes" => Base.encode64("first build output\n")}
      event_fixture(older, 60, "run.log", log)
      {:ok, _} = Projector.project(older)

      view = open(conn, runs(scope, "?run=#{older.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert has_element?(view, "#runs-preview h2", "Run #{older.number}")
      assert text(view, "#runs-preview-denials") =~ "1 files.cdn.example"
      assert has_element?(view, "#runs-preview-denials .q-pv-dest", "files.cdn.example:443")
      refute has_element?(view, "#runs-preview-log")
      refute has_element?(view, "#runs-preview .q-pv-term")
      refute has_element?(view, "#runs-preview a", "Full log")
      refute has_element?(view, "#runs-preview a[href$='/terminal']")
      refute render(view) =~ "first build output"
      assert preview_lines(view) == []

      # A change to the run reads the preview again, and still no line of the log.
      log = %{"stream" => "stdout", "bytes" => Base.encode64("second build output\n")}
      event_fixture(older, 61, "run.log", log)
      {:ok, _} = Projector.project(older)
      render_async(view)

      refute has_element?(view, "#runs-preview-log")
      refute render(view) =~ "build output"
      assert preview_lines(view) == []
    end

    test "where the run's Terminal is hidden from the reader, the preview shows none of the log",
         %{conn: conn, older: older, scope: scope} do
      log = %{"stream" => "stdout", "bytes" => Base.encode64("first build output\n")}
      event_fixture(older, 60, "run.log", log)
      {:ok, _} = Projector.project(older)
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)

      # Shown, the box and its lines are there; hidden, the part or its feature, none.
      :ok = Apiary.EditionStubs.HidesNamed.put([])
      view = open(conn, runs(scope, "?run=#{older.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)
      assert text(view, "#runs-preview-log") == "first build output"
      assert has_element?(view, "#runs-preview a[href$='/terminal']", "Full log")

      :ok = Apiary.EditionStubs.HidesNamed.put([:"observability.terminal"])
      view = open(conn, runs(scope, "?run=#{older.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)

      assert has_element?(view, "#runs-preview h2", "Run #{older.number}")
      assert has_element?(view, "#runs-preview-denials .q-pv-dest", "files.cdn.example:443")
      refute has_element?(view, "#runs-preview-log")
      refute has_element?(view, "#runs-preview .q-pv-term")
      refute has_element?(view, "#runs-preview a", "Full log")
      refute has_element?(view, "#runs-preview a[href$='/terminal']")
      refute render(view) =~ "Terminal, last lines"
      refute render(view) =~ "Terminal, live"
      refute render(view) =~ "first build output"
      assert preview_lines(view) == []
    end

    test "a link with a run shows it; a run of another workspace or no run at all is not shown",
         %{conn: conn, older: older, scope: scope} do
      view = open(conn, runs(scope, "?run=#{older.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)
      assert has_element?(view, "#runs-preview h2", "Run #{older.number}")

      # A number this workspace has not got: the highest here, and one more over there.
      other = scope_fixture()

      %{rows: [[highest]]} =
        Repo.query!("SELECT max(number) FROM runs WHERE workspace_id = $1", [
          Ecto.UUID.dump!(scope.workspace.id)
        ])

      theirs =
        Enum.map(0..highest, fn _ -> started_run(other, shop()) end) |> List.last()

      assert theirs.number == highest + 1
      view = open(conn, runs(scope, "?run=#{theirs.number}"))
      render_hook(view, "viewport", %{"wide" => true})
      render_async(view)
      refute has_element?(view, "#runs-preview h2")

      # A run of another page cannot be chosen from this one.
      render_hook(view, "select", %{"id" => Integer.to_string(theirs.number)})
      refute_patched(view)

      assert {:error, {:live_redirect, %{to: to}}} = live(conn, runs(scope, "?run=nope"))
      assert to == runs(scope)
    end

    test "`?run=` takes the run's `rn_` id only: the node's run id is dropped as any bad value is",
         %{conn: conn, older: older, scope: scope} do
      for bad <- [older.node_run_id, older.id, String.slice(older.public_id, 0, 11)] do
        assert {:error, {:live_redirect, %{to: to}}} = live(conn, runs(scope, "?run=#{bad}"))
        assert to == runs(scope)
      end

      # Chosen by a row's event, the node's run id chooses nothing either.
      view = open(conn, scope)
      render_hook(view, "select", %{"id" => older.node_run_id})
      refute_patched(view)
    end
  end

  describe "accessibility" do
    test "the controls are buttons and named dialogs, tips are text", %{
      conn: conn,
      scope: scope
    } do
      quiet = started_run(scope, shop(), ago: 600, heartbeat: {47, 510, 30})
      view = open(conn, scope)

      assert has_element?(view, "#runs-query[role=search] label", "Filter runs")
      assert has_element?(view, "#runs-query-input[name=q]")
      assert has_element?(view, "#runs-filter-panel[role=group][aria-label=Filter]")
      assert has_element?(view, "#runs-sort-button[aria-haspopup=menu]")
      assert has_element?(view, "#runs-per button[type=button][aria-pressed=true]", "50")

      # What a sighted reader gets from the tooltip is in the text for everyone else.
      assert has_element?(view, "#{row(quiet)} .q-quiet[tabindex='0'] .sr-only", "After 1 m 30 s")
      assert has_element?(view, "#{row(quiet)} .q-rl-dur [tabindex='0'] .sr-only", "clock stops")
    end

    test "the table keeps its roles whole, headers included", %{conn: conn, scope: scope} do
      run = started_run(scope, shop())
      view = open(conn, scope)

      assert has_element?(view, "#runs-region[role=region][tabindex='0'][aria-label=Runs]")
      assert has_element?(view, "table#runs[role=table] > thead[role=rowgroup] > tr[role=row]")
      assert has_element?(view, "#runs th[role=columnheader][scope=col]", "Denied")
      assert has_element?(view, "#runs > tbody[role=rowgroup] > #{row(run)}[role=row]")
      refute has_element?(view, "#runs th:not([role=columnheader])")
      refute has_element?(view, "#{row(run)} td:not([role=cell])")
    end
  end

  describe "pages keep the URL" do
    test "fifty a page, newer and older, the page size and a jump to a day", %{
      conn: conn,
      scope: scope
    } do
      # Taken before the runs: their day is this one or, past midnight, the next.
      at = DateTime.utc_now()
      for _ <- 1..51, do: run_fixture(scope)
      view = open(conn, scope)

      assert text(view, "#runs-footer") == "1–50 of 51"
      assert has_element?(view, "#runs-previous[disabled]", "Newer")

      view |> element("#runs-next", "Older") |> render_click()
      assert_patch(view, runs(scope, "?page=2"))
      render_async(view)
      assert text(view, "#runs-footer") == "51–51 of 51"
      assert has_element?(view, "#runs-next[disabled]")

      view |> element("#runs-per button", "25") |> render_click()
      assert_patch(view, runs(scope, "?per=25"))
      render_async(view)
      assert text(view, "#runs-footer") == "1–25 of 51"

      # Every run was pinged on the day of `at` or after: a day before it is past the last of
      # them, whenever the clock turns midnight.
      view
      |> form("#runs-jump-form", %{"date" => Date.to_iso8601(Date.add(DateTime.to_date(at), -1))})
      |> render_submit()

      assert_patch(view, runs(scope, "?page=3&per=25"))
    end

    test "Jump to date is for the orders by time only", %{conn: conn, scope: scope} do
      run_fixture(scope)
      assert has_element?(open(conn, scope), "#runs-jump")
      refute has_element?(open(conn, runs(scope, "?sort=longest")), "#runs-jump")
    end

    test "Jump to date says which run it lands on, on the reader's day",
         %{conn: conn, scope: scope} do
      run_fixture(scope)

      assert text(open(conn, scope), "#runs-jump .q-jumpdate-note") ==
               "The page of the first run started on or before that day."

      assert text(open(conn, runs(scope, "?sort=oldest")), "#runs-jump .q-jumpdate-note") ==
               "The page of the first run started on or after that day."
    end

    test "Jump to date answers a day it cannot go to under the field, and stays open",
         %{conn: conn, scope: scope} do
      run_fixture(scope)
      view = open(conn, scope)

      view |> form("#runs-jump-form", %{"date" => ""}) |> render_submit()
      assert has_element?(view, "#runs-jump-date-error", "Choose a day to jump to.")
      assert has_element?(view, ~s|#runs-jump-date[aria-invalid="true"]|)
      refute_push_event(view, "menu:close", _)

      view |> form("#runs-jump-form", %{"date" => "1999-12-31"}) |> render_submit()
      assert has_element?(view, "#runs-jump-date-error", "from the year 2000 to 2999")

      # Changing the day takes the error away.
      view |> form("#runs-jump-form", %{"date" => "2026-01-02"}) |> render_change()
      refute has_element?(view, "#runs-jump-date-error")

      view |> form("#runs-jump-form", %{"date" => "2026-01-02"}) |> render_submit()
      assert_push_event(view, "menu:close", %{id: "runs-jump"})
      refute has_element?(view, "#runs-jump-date-error")
    end
  end

  describe "live" do
    test "a run on the page changes in place", %{conn: conn, scope: scope} do
      run = started_run(scope, shop(), ago: 30)
      view = open(conn, scope)
      assert text(view, row(run)) =~ "Running"
      assert text(view, "#runs-view-alive") == "Alive 1"

      event_fixture(run, 60, "run.exited", %{
        "state" => "succeeded",
        "exit_code" => 0,
        "duration_ms" => 30_000
      })

      {:ok, _} = Projector.project(run)

      assert text(view, row(run)) =~ "Completed"
      assert text(view, row(run)) =~ "30 s"
      render_async(view)
      assert text(view, "#runs-view-alive") == "Alive 0"
    end

    test "changes inside a window are collected and applied together, without a query per message",
         %{conn: conn, scope: scope} do
      run = started_run(scope, shop(), ago: 30)
      other = started_run(scope, shop(), ago: 20)
      view = open(conn, scope)

      # The first change opens the window and is applied at once.
      Runs.broadcast_changed(%{Repo.reload!(run) | runtime: "first"})
      assert text(view, row(run)) =~ "first"

      # The rest wait for the window's end, the last word on each run winning.
      for runtime <- ~w(second third fourth) do
        Runs.broadcast_changed(%{Repo.reload!(run) | runtime: runtime})
      end

      Runs.broadcast_changed(%{Repo.reload!(other) | runtime: "other-runtime"})
      assert text(view, row(run)) =~ "first"
      refute text(view, row(other)) =~ "other-runtime"

      send(view.pid, :flush_runs)
      assert text(view, row(run)) =~ "fourth"
      assert text(view, row(other)) =~ "other-runtime"

      # A window with nothing in it closes; the next change is applied at once again.
      send(view.pid, :flush_runs)
      Runs.broadcast_changed(%{Repo.reload!(run) | runtime: "fifth"})
      assert text(view, row(run)) =~ "fifth"
    end

    test "a new run is counted, not inserted, until the reader asks", %{conn: conn, scope: scope} do
      first = started_run(scope, shop(), ago: 30)
      view = open(conn, scope)

      new = started_run(scope, shop(), ago: 1)
      refute has_element?(view, row(new))
      assert text(view, "#runs-new") == "1 new run"
      # Said politely, and never followed for the reader.
      assert has_element?(view, "#runs-new-status[role=status][aria-live=polite] #runs-new")
      refute has_element?(view, "#runs-new[phx-hook]")

      # More of the same run's batches do not count it twice.
      Runs.broadcast_changed(Repo.reload!(new))
      send(view.pid, :flush_runs)
      assert text(view, "#runs-new") == "1 new run"

      view |> element("#runs-new") |> render_click()
      render_async(view)
      assert has_element?(view, row(new))
      assert has_element?(view, row(first))
      refute has_element?(view, "#runs-new")
    end

    test "a new run the filters do not return is not announced", %{conn: conn, scope: scope} do
      started_run(scope, shop(), about: %{"title" => "first-title"}, ago: 30)
      view = open(conn, runs(scope, "?q=first-title"))
      started_run(scope, shop(), about: %{"title" => "second-title"}, ago: 1)
      refute has_element?(view, "#runs-new")
    end

    test "another workspace's run changes nothing", %{conn: conn, scope: scope} do
      started_run(scope, shop())
      view = open(conn, scope)
      started_run(scope_fixture(), shop(), ago: 1)
      refute has_element?(view, "#runs-new")
    end

    test "the quiet state is the server's, on a change and on its timer", %{
      conn: conn,
      scope: scope
    } do
      run = started_run(scope, shop(), ago: 100, heartbeat: {5, 90, 30})
      view = open(conn, scope)
      refute has_element?(view, "#{row(run)} .q-quiet")

      Repo.update_all(Apiary.Runs.Run,
        set: [last_heartbeat_at: DateTime.add(DateTime.utc_now(), -40, :second)]
      )

      Runs.broadcast_changed(Repo.reload!(run))
      assert has_element?(view, "#{row(run)} .q-quiet")

      send(view.pid, :quiet_tick)
      assert has_element?(view, "#{row(run)} .q-quiet")
    end

    test "the sidebar counts the runs alive now, on every page of the workspace", %{
      conn: conn,
      scope: scope
    } do
      # A page of the workspace that does not follow the runs itself; a page of settings
      # lists the settings in the sidebar, and has no Runs entry to count beside.
      {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/network")
      refute has_element?(view, "#nav-runs-alive")

      run = started_run(scope, shop(), ago: 5)
      assert text(view, "#nav-runs-alive") == "1"
      assert has_element?(view, "#nav-runs-alive[title='1 run alive now']")

      # Within the window a change is remembered, and counted when the window ends.
      event_fixture(run, 60, "run.exited", %{"state" => "succeeded", "exit_code" => 0})
      {:ok, _} = Projector.project(run)
      send(view.pid, :alive_window_over)
      refute has_element?(view, "#nav-runs-alive")
    end
  end
end

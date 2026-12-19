defmodule ApiaryWeb.RunLive.PolicyTest do
  @moduledoc """
  The run page and the security policy: the header's version and drift mark, the
  timeline's "Policy applied again", and Allow and Deny from a row of the connections tab.
  """
  use ApiaryWeb.ConnCase, async: true

  # Every test here is a rule, a version or a policy on the run's pages: `security`.
  @moduletag needs: :security

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Apiary.RunListFixtures, only: [shop: 0]

  alias Apiary.Policy
  alias Apiary.Repo
  alias Apiary.Runs
  alias Apiary.Runs.{Connection, Projector, Record, Run}
  alias ApiaryWeb.RunComponents

  setup :register_and_log_in_user

  @other "sha256=" <> String.duplicate("0f", 32)

  @denied %{
    "host" => "files.cdn.example",
    "decision" => "denied",
    "rule" => "",
    "outcome" => "refused"
  }
  @registry %{"host" => "registry.example", "rule" => "registry.example"}
  @paste %{
    "host" => "bin.paste.example",
    "decision" => "denied",
    "rule" => "",
    "outcome" => "refused"
  }
  # The hints of a lock where no rule can change what became of a request.
  @wall_own_address "The wall refused this, not a rule. A rule naming this exact host opens the machine's addresses to it; link-local addresses never open."
  @wall_host_form "The wall refused this, not a rule: no rule can name a host written this way."
  @wall_ambiguous_path "The wall refused this, not a rule: the request's path reads two ways. A request with a plain path gets through."
  @unnameable "No rule can name this host."

  @wall %{
    "host" => "169.254.169.254",
    "port" => 80,
    "decision" => "denied",
    "rule" => "wall:own-address",
    "outcome" => "refused"
  }

  # A run of github.example/acme/shop, or of the target `labels:` name: started, a
  # policy applied, the egress given, and with `again:` a second policy applied;
  # `exit: true` ends it.
  defp policy_run(scope, opts \\ []) do
    run = run_fixture(scope)
    time = DateTime.add(DateTime.utc_now(), -60, :second)
    at = &DateTime.add(time, &1, :second)
    labels = opts[:labels] || shop()

    event_fixture(run, 2, "run.started", started_data(%{"labels" => labels}), time: time)

    event_fixture(
      run,
      3,
      "run.policy_applied",
      applied(opts[:applied], ["registry.example"], opts[:mode] || "enforce"),
      time: at.(1)
    )

    for {egress, n} <- Enum.with_index(Keyword.get(opts, :egress, []), 4) do
      event_fixture(run, n, "run.egress", egress_data(egress), time: at.(n))
    end

    if again = opts[:again] do
      event_fixture(
        run,
        30,
        "run.policy_applied",
        applied(again, ["registry.example", "files.cdn.example"]),
        time: at.(30)
      )
    end

    if opts[:exit] do
      event_fixture(run, 50, "run.exited", %{"state" => "succeeded", "exit_code" => 0},
        time: at.(45)
      )
    end

    {:ok, run} = Projector.project(run)
    run
  end

  defp applied(digest, allow, mode \\ "enforce")

  defp applied(nil, allow, mode), do: %{"mode" => mode, "allow" => allow, "source" => "none"}

  defp applied(digest, allow, mode) do
    %{
      "mode" => mode,
      "allow" => allow,
      "source" => "fetched",
      "url" => "https://qory.example/v1/run-configuration",
      "digest" => String.duplicate("ab", 32),
      "run_configuration" => digest
    }
  end

  # What the run's last batch named in X-Qory-Run-Configuration.
  defp report(%Run{} = run, digest) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id),
      set: [reported_run_configuration_digest: digest]
    )

    run = Repo.get!(Run, run.id)
    Runs.broadcast_changed(run)
    run
  end

  defp target(scope, run) do
    {:ok, target} = Policy.get_target(scope, Repo.get!(Run, run.id).target_id)
    target
  end

  defp in_force(scope, holder) do
    {:ok, configuration} = Policy.current_configuration(scope, holder)
    configuration
  end

  defp connection_id(run, host) do
    Repo.one!(from c in Connection, where: c.run_id == ^run.id and c.host == ^host, select: c.id)
  end

  defp connections(conn, scope, run) do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}/network")

    view
  end

  # The tooltip of the policy digest that is no version here.
  defp unrendered_title(view) do
    [title] =
      view
      |> element("#policy-unrendered")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("title")

    title
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.replace("&#39;", "'")
    |> String.trim()
  end

  # The change reaches the page on the policy's own topic, once: the sidebar's hook lets
  # it through to a page that subscribed, and leaves the process one subscription. Only
  # the 250 ms of coalescing is skipped, not waited.
  defp heard_policy_change(view, scope) do
    # answered after the broadcast, which was sent before this was asked
    assert :sys.get_state(view.pid).socket.assigns.policy_flush_scheduled

    subscriptions =
      Apiary.PubSub
      |> Registry.lookup(Policy.topic(scope.workspace.id))
      |> Enum.count(fn {pid, _} -> pid == view.pid end)

    assert subscriptions == 1
    send(view.pid, :policy_flush)
  end

  defp enforce(scope) do
    {:ok, _} = Policy.allow(scope, nil, %{host: "registry.example"})
    {:ok, _} = Policy.set_mode(scope, "enforce")
    :ok
  end

  describe "the header's policy cell" do
    test "the version the run reported links to that exact version", %{conn: conn, scope: scope} do
      run = policy_run(scope, applied: @other)
      target = target(scope, run)
      enforce(scope)
      {:ok, _} = Policy.allow(scope, target, %{host: "mcp.acme.example"})
      configuration = in_force(scope, target)
      run = report(run, configuration.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      path =
        workspace_path(
          scope,
          "/targets/#{target.public_id}/policy/versions/#{configuration.version}"
        )

      assert has_element?(
               view,
               ~s(#run-facts a.q-ver[href="#{path}"]),
               "v#{configuration.version}"
             )

      assert text(view, "#run-facts") =~ String.slice(configuration.digest, 7, 12)
      refute has_element?(view, "#run-drift")
      refute has_element?(view, "#run-behind")
    end

    test "a digest of the workspace's baseline says so", %{conn: conn, scope: scope} do
      run = policy_run(scope, applied: @other)
      enforce(scope)
      configuration = in_force(scope, nil)
      run = report(run, configuration.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert has_element?(
               view,
               ~s(#run-facts a.q-ver[href="#{workspace_path(scope)}/policy/versions/#{configuration.version}"])
             )

      assert text(view, "#run-facts") =~ "v#{configuration.version} · of the workspace's policy"
    end

    test "behind a target's version while on the baseline's: both numberings are named", %{
      conn: conn,
      scope: scope
    } do
      run = policy_run(scope, applied: @other)
      target = target(scope, run)
      enforce(scope)
      {:ok, _} = Policy.allow(scope, nil, %{host: "one.example"})
      baseline = in_force(scope, nil)
      run = report(run, baseline.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert text(view, "#run-facts") =~ "v#{baseline.version} · of the workspace's policy"

      # the target's first rule gives it a numbering of its own, at v1
      {:ok, _} = Policy.allow(scope, target, %{host: "files.cdn.example"})
      own = in_force(scope, target)
      assert own.version == 1
      heard_policy_change(view, scope)

      # A target no other system has is named by its path alone.
      assert text(view, "#run-drift") == "Behind v1 · acme/shop"

      notice = text(view, "#run-behind")
      assert notice =~ "It last reported v#{baseline.version} of the workspace's policy"
      assert notice =~ " acme/shop's v1"
      refute notice =~ "github.example"
      assert notice =~ "is in force"
      # the two numberings do not compare: the link opens the version in force
      path = target_page_path(scope, "github.example", "acme/shop", "/policy/versions/1")

      assert has_element?(
               view,
               ~s(#run-behind-diff[href="#{path}"]),
               "Open acme/shop's v1"
             )

      # Details names both
      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert text(view, "#policy-version") =~ "v#{baseline.version} · of the workspace's policy"
      assert text(view, "#policy-in-force") =~ "v1 · of acme/shop"
    end

    test "a digest no version here has is not rendered here, and links nowhere", %{
      conn: conn,
      scope: scope
    } do
      run = policy_run(scope, applied: @other)
      enforce(scope)
      run = report(run, @other)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert text(view, "#policy-unrendered") ==
               "0f0f0f0f0f0f Not a version made in this workspace"

      assert unrendered_title(view) ==
               "The run's policy digest matches no version made here: the machine used a policy file on the machine, or the run started with --local."

      refute has_element?(view, "#run-facts a.q-ver")
    end

    test "a run that built the environment image under the default policy of a workspace that serves none shows its digest, never the document of no policy's",
         %{conn: conn, scope: scope} do
      no_policy_version!(scope.workspace)
      {:ok, document} = Policy.default_document(scope.workspace.id)

      {:ok, composed} =
        Apiary.Policy.ComposedConfiguration.serve_default(
          scope.organisation.id,
          scope.workspace.id,
          document,
          nil,
          false,
          nil
        )

      run = policy_run(scope, applied: composed.digest, mode: "observe")
      run = report(run, composed.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      "sha256=" <> hex = composed.digest
      no_policy = Apiary.Policy.Render.digest(Apiary.Policy.Render.no_policy_document())
      "sha256=" <> no_policy_hex = no_policy

      assert text(view, "#policy-unrendered") ==
               String.slice(hex, 0, 12) <> " Not a version made in this workspace"

      assert unrendered_title(view) ==
               "This run built the environment image under Qory Apiary's default policy, because this workspace had no policy version when the run started."

      refute render(view) =~ String.slice(no_policy_hex, 0, 12)
      refute text(view, "#run-facts") =~ "no policy"
    end

    test "a run that built the environment image under the default policy keeps its tooltip after the workspace makes version 1",
         %{conn: conn, scope: scope} do
      no_policy_version!(scope.workspace)
      {:ok, document} = Policy.default_document(scope.workspace.id)

      {:ok, composed} =
        Apiary.Policy.ComposedConfiguration.serve_default(
          scope.organisation.id,
          scope.workspace.id,
          document,
          nil,
          false,
          nil
        )

      run = policy_run(scope, applied: composed.digest, mode: "observe")
      run = report(run, composed.digest)
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      "sha256=" <> hex = composed.digest

      assert text(view, "#policy-unrendered") ==
               String.slice(hex, 0, 12) <> " Not a version made in this workspace"

      assert unrendered_title(view) ==
               "This run built the environment image under Qory Apiary's default policy, because this workspace had no policy version when the run started."
    end

    test "an alive run that reported another digest is behind, until it reports the one in force",
         %{conn: conn, scope: scope} do
      run = policy_run(scope, applied: @other)
      target = target(scope, run)
      enforce(scope)
      {:ok, _} = Policy.allow(scope, target, %{host: "mcp.acme.example"})
      old = in_force(scope, target)
      run = report(run, old.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      refute has_element?(view, "#run-drift")

      # someone changes the policy: the page hears of it on the policy's topic
      {:ok, _} = Policy.allow(scope, target, %{host: "files.cdn.example"})
      new = in_force(scope, target)
      heard_policy_change(view, scope)

      # versions count per holder: every one named says whose it is
      assert text(view, "#run-drift") == "Behind v#{new.version} · acme/shop"
      assert text(view, "#run-behind") =~ "This run is behind the policy in force."
      assert text(view, "#run-behind") =~ "It last reported acme/shop's v#{old.version}"
      assert text(view, "#run-behind") =~ " acme/shop's v#{new.version}"
      assert text(view, "#run-behind") =~ "it decides by acme/shop's v#{old.version}"
      refute text(view, "#run-behind") =~ "github.example"

      compare =
        target_page_path(scope, "github.example", "acme/shop", "/policy/versions/#{new.version}") <>
          "?compare=#{old.version}"

      assert has_element?(view, ~s(#run-behind-diff[href="#{compare}"]))
      assert text(view, "#run-announcer") == "This run is behind the policy in force."

      # the run reloads: its next batch names the new digest
      report(run, new.digest)
      refute has_element?(view, "#run-drift")
      refute has_element?(view, "#run-behind")
      assert has_element?(view, "#run-facts a.q-ver", "v#{new.version}")
    end

    test "an ended run is never behind: it ran under what it ran under", %{
      conn: conn,
      scope: scope
    } do
      run = policy_run(scope, applied: @other, exit: true)
      target = target(scope, run)
      enforce(scope)
      old = in_force(scope, nil)
      run = report(run, old.digest)
      {:ok, _} = Policy.allow(scope, target, %{host: "files.cdn.example"})

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      refute has_element?(view, "#run-drift")
      refute has_element?(view, "#run-behind")
      assert has_element?(view, "#run-facts a.q-ver", "v#{old.version}")
    end

    test "a workspace whose policy nobody has made shows no version and no drift", %{
      conn: conn,
      scope: scope
    } do
      run = policy_run(scope)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      refute has_element?(view, "#run-facts a.q-ver")
      refute has_element?(view, "#run-drift")
      assert text(view, "#run-facts") =~ "no policy"
    end
  end

  describe "the timeline" do
    test "a second policy applied is a reload, with the delta of the two events", %{
      conn: conn,
      scope: scope
    } do
      enforce(scope)
      v1 = in_force(scope, nil)
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})
      v2 = in_force(scope, nil)
      run = policy_run(scope, applied: v1.digest, again: v2.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert text(view, "#e-3") =~ "Policy applied"
      refute text(view, "#e-3") =~ "again"

      assert has_element?(
               view,
               ~s(#e-3 a.q-ver[href="#{workspace_path(scope)}/policy/versions/#{v1.version}"])
             )

      again = text(view, "#e-30")
      assert again =~ "Policy applied again"
      assert again =~ "reloaded · enforce · 2 hosts allowed"
      assert text(view, "#e-30 .q-delta-add") == "+ Added: files.cdn.example"
      refute has_element?(view, "#e-30 .q-delta-del")

      assert has_element?(
               view,
               ~s(#e-30 a.q-ver[href="#{workspace_path(scope)}/policy/versions/#{v2.version}"])
             )

      assert text(view, "#e-30-reload") =~
               "The gateway fetched a new run configuration after Qory Apiary's answer named a new digest."

      # The policy compared with is named by its time, a link to it.
      assert text(view, "#e-30-reload") =~
               ~r/applied at \d\d:\d\d:\d\d : 1 host added, none removed\./

      assert has_element?(view, ~s(#e-30-reload a[href*="seq=3"]))

      assert text(view, "#e-30-reload") =~
               "Connections before this item were decided by v#{v1.version} of the workspace's policy."

      assert text(view, "#e-30 .q-pv") == "v#{v2.version} · of the workspace's policy"
    end

    test "a reload that names the digest it had is not called new", %{conn: conn, scope: scope} do
      enforce(scope)
      v = in_force(scope, nil)
      run = policy_run(scope, applied: v.digest, again: v.digest)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      sentence = text(view, "#e-30-reload")
      refute sentence =~ "new"

      assert sentence =~
               "The gateway fetched its run configuration again; the digest is the one it had."
    end

    test "a reload's deny list: the count on the item, chips with the deny mark, the Details",
         %{conn: conn, scope: scope} do
      run = run_fixture(scope)
      time = DateTime.add(DateTime.utc_now(), -60, :second)
      event_fixture(run, 2, "run.started", started_data(%{"labels" => shop()}), time: time)

      event_fixture(
        run,
        3,
        "run.policy_applied",
        Map.put(applied(nil, ["api.example"], "observe"), "deny", ["t.example"]),
        time: time
      )

      event_fixture(
        run,
        9,
        "run.policy_applied",
        Map.put(applied(nil, ["api.example"], "observe"), "deny", ["u.example", "v.example"]),
        time: time
      )

      {:ok, run} = Projector.project(run)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert text(view, "#e-3") =~ "observe · 1 host allowed · denies 1 host"
      assert text(view, "#e-9") =~ "reloaded · observe · 1 host allowed · denies 2 hosts"

      html = view |> element("#e-9") |> render()
      assert length(Regex.scan(~r/q-delta-deny-add/, html)) == 2
      assert length(Regex.scan(~r/q-delta-deny-del/, html)) == 1
      assert html =~ "hero-no-symbol-micro"
      assert text(view, "#e-9 .q-delta-deny-del") == "− Deny removed: t.example"
      refute has_element?(view, "#e-9 .q-delta-add")

      assert text(view, "#e-9-reload") =~
               "the same hosts are allowed; denies 2 hosts more and 1 host fewer."

      {:ok, _view, html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      details = html |> String.replace(~r/<[^>]+>/, " ") |> String.replace(~r/\s+/, " ")
      assert details =~ "Allowed hosts api.example"
      assert details =~ "Denied hosts u.example, v.example"
    end

    test "a host of an event is text, whatever it holds", %{conn: conn, scope: scope} do
      run = run_fixture(scope)
      time = DateTime.add(DateTime.utc_now(), -60, :second)
      event_fixture(run, 2, "run.started", started_data(%{"labels" => shop()}), time: time)
      event_fixture(run, 3, "run.policy_applied", applied(nil, []), time: time)

      event_fixture(
        run,
        9,
        "run.policy_applied",
        applied(nil, [
          "<script>alert(1)</script>",
          "a.example",
          "b.example",
          "c.example",
          "d.example"
        ]),
        time: time
      )

      {:ok, run} = Projector.project(run)

      {:ok, view, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      html = view |> element("#e-9") |> render()
      refute html =~ "<script>alert"
      assert html =~ "&lt;script&gt;"
      # three chips, and the rest counted
      assert length(Regex.scan(~r/q-delta-add/, html)) == 3
      assert text(view, "#e-9") =~ "and 2 more"
    end
  end

  describe "the slot of a row" do
    setup %{scope: scope} do
      enforce(scope)
      {:ok, rule} = Policy.deny(scope, nil, %{host: "*.paste.example"})
      {:ok, _} = Policy.lock(scope, rule)
      run = policy_run(scope, egress: [@registry, @denied, @paste, @wall])
      %{run: run}
    end

    test "a harness fetch has no Allow, Deny or lock, and a crafted event opens nothing", %{
      conn: conn,
      scope: scope
    } do
      fetch = Map.merge(@denied, %{"channel" => "stack", "host" => "git.example"})

      run =
        policy_run(scope,
          egress: [Map.put(@denied, "channel", "stack"), @denied, fetch]
        )

      ids =
        Repo.all(
          from c in Connection,
            where: c.run_id == ^run.id,
            select: {{c.host, c.channel}, c.id}
        )
        |> Map.new()

      view = connections(conn, scope, run)
      stack = "#cx-#{ids[{"git.example", "stack"}]}"
      session = "#cx-#{ids[{"files.cdn.example", "session"}]}"

      # A host the session reached too is one row, the session's, with its Allow and Deny.
      refute has_element?(view, "#cx-#{ids[{"files.cdn.example", "stack"}]}")
      refute has_element?(view, session <> "-stack")
      assert has_element?(view, "button" <> session <> "-allow")
      assert has_element?(view, "button" <> session <> "-deny")

      # A host only a harness fetch reached says so, and no rule is made from it.
      assert has_element?(view, stack <> "-stack", "Harness fetch")

      for suffix <- ~w(-allow -deny -lock),
          do: refute(has_element?(view, stack <> suffix), suffix)

      for id <- [ids[{"git.example", "stack"}], ids[{"files.cdn.example", "stack"}]],
          action <- ~w(allow deny),
          do: render_click(view, "rule_open", %{"id" => id, "action" => action})

      refute has_element?(view, "#rule-panel")
    end

    test "Allow and Deny as icons, the padlock, and a lock for the wall", %{
      conn: conn,
      run: run,
      scope: scope
    } do
      view = connections(conn, scope, run)
      id = &"#cx-#{connection_id(run, &1)}"

      # No rule decides it: Allow and Deny, each with a hint and the host in its name.
      cdn = id.("files.cdn.example")
      assert has_element?(view, ~s(button#{cdn}-allow[aria-label="Allow files.cdn.example"]))
      assert has_element?(view, ~s(button#{cdn}-deny[data-tip="Deny files.cdn.example"]))

      # A rule allows it: Deny alone.
      assert has_element?(view, "button" <> id.("registry.example") <> "-deny")
      refute has_element?(view, id.("registry.example") <> "-allow")

      # No ⋯ menu and no bordered button on any row; the host has its copy icon.
      refute has_element?(view, "#run-connections .q-rowmenu")
      refute has_element?(view, "#run-connections .q-rowbtn")
      assert has_element?(view, cdn <> "-copy[data-copy='files.cdn.example']")

      assert has_element?(
               view,
               ~s(button#{id.("bin.paste.example")}-lock[aria-label^="A locked workspace rule denies *.paste.example. Locked by #{scope.user.email} on "])
             )

      assert has_element?(
               view,
               ~s(span#{id.("169.254.169.254")}-lock[tabindex="0"][data-tip="#{@wall_own_address}"])
             )

      refute has_element?(view, "#rule-panel")
    end

    test "a lock where no rule can change a row, its hint why: the wall's reason, or the host",
         %{conn: conn, scope: scope} do
      denied = &Map.merge(%{"decision" => "denied", "rule" => "", "outcome" => "refused"}, &1)

      run =
        policy_run(scope,
          egress: [
            denied.(%{"host" => "Files.CDN.example.", "rule" => "wall:host-form"}),
            denied.(%{
              "host" => "api.example",
              "path" => "/a/%2e%2e/b",
              "path_rule" => "wall:ambiguous-path"
            }),
            denied.(%{"host" => "10.0.0.012"}),
            denied.(%{"host" => "other.example", "rule" => "wall:some-other-reason"})
          ]
        )

      view = connections(conn, scope, run)
      id = &"#cx-#{connection_id(run, &1)}"

      for {host, tip} <- [
            {"Files.CDN.example.", @wall_host_form},
            {"api.example", @wall_ambiguous_path},
            {"10.0.0.012", @unnameable},
            # A reason the page has no words for keeps the hint it had.
            {"other.example", "No rule changes this"}
          ] do
        lock = id.(host) <> "-lock"

        assert has_element?(
                 view,
                 ~s(span#{lock}.q-act-lock.tooltip[tabindex="0"][role=img][data-tip="#{tip}"][aria-label="#{tip}"])
               ),
               host

        refute has_element?(view, id.(host) <> "-allow"), host
        refute has_element?(view, id.(host) <> "-deny"), host
      end
    end

    test "a refused request to a tool's host acts on its host and path, as any row does", %{
      conn: conn,
      scope: scope
    } do
      refused =
        tool_invocation_data(%{
          "path" => "/media/acme/other/checkout.png",
          "path_rule" => "",
          "decision" => "denied",
          "outcome" => "refused",
          "rule" => ""
        })

      run = policy_run(scope, egress: [refused])
      view = connections(conn, scope, run)
      id = connection_id(run, "files.tools.internal")

      refute has_element?(view, "#cx-#{id} .q-dest-tool")
      assert has_element?(view, "#cx-#{id} .q-dest", "files.tools.internal")
      assert has_element?(view, "button#cx-#{id}-allow[aria-label='Allow files.tools.internal']")

      view |> element("#cx-#{id}-allow") |> render_click()
      assert text(view, "#rule-panel-title") =~ "files.tools.internal"
    end

    test "the panel asks for whom, the target first, and says what happens next", %{
      conn: conn,
      run: run,
      scope: scope
    } do
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert has_element?(view, ~s(#cx-#{id}-allow[aria-controls="cx-#{id}-panel"]))
      refute has_element?(view, "#cx-#{id}-allow[aria-haspopup]")
      view |> element("#cx-#{id}-allow") |> render_click()

      # In place, right under the row, in the table: no overlay.
      assert has_element?(
               view,
               ~s(tr#cx-#{id} + tr#cx-#{id}-panel #rule-panel[role=group][data-anchor="cx-#{id}-allow"][data-back="cx-#{id}-rule cx-#{id}-after-rule cx-#{id}-copy"])
             )

      refute has_element?(view, "#rule-panel[popover], #rule-panel[role=dialog]")
      assert text(view, "#rule-panel-title") == "Allow files.cdn.example"
      # The option chosen takes the focus; Enter sends the form once it can be sent.
      assert has_element?(
               view,
               ~s(#rule-panel input[name=for][value=target][checked][data-autofocus])
             )

      assert has_element?(view, "#rule-panel-form button[type=submit]:not([disabled])")
      assert text(view, "#rule-panel") =~ "This repository acme/shop"
      assert text(view, "#rule-panel") =~ "The whole workspace"
      assert has_element?(view, ~s(#cx-#{id}-allow[aria-expanded=true]))
      assert text(view, "#rule-panel-submit") == "Allow for this repository"

      # this run holds no configuration fetched from here
      assert text(view, "#rule-panel-next") =~
               "Takes effect in running sessions within a heartbeat, about 30 s. This run uses its machine's policy"

      view |> form("#rule-panel-form", %{"for" => "workspace"}) |> render_change()
      assert text(view, "#rule-panel-submit") == "Allow for the workspace"

      view |> element("#rule-panel-cancel") |> render_click()
      refute has_element?(view, "#rule-panel")
      assert has_element?(view, ~s(#cx-#{id}-allow[aria-expanded=false]))
    end

    test "allowing keeps the record as it was and adds the line after", %{
      conn: conn,
      scope: scope
    } do
      # a run that fetched the configuration in force, and reports it
      digest = in_force(scope, nil).digest
      run = policy_run(scope, applied: digest, egress: [@registry, @denied])
      target = target(scope, run)
      run = report(run, digest)
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")

      # before the rule, the row has no line after it and its reason is in the present
      refute has_element?(view, "#cx-#{id}-after")
      assert text(view, "#cx-#{id}") =~ "No rule matches. Enforce mode denies it."

      view |> element("#cx-#{id}-allow") |> render_click()

      assert text(view, "#rule-panel-next") =~
               "This run is alive: its next attempt can succeed."

      view |> form("#rule-panel-form") |> render_submit()

      # the rule is the target's, made by the domain
      assert [%{host: "files.cdn.example", action: "allow"}] =
               Policy.list_rules(scope, target)

      new = in_force(scope, target)

      # the row is the record: still denied, the same counts; its reason, in the cell, the
      # fold and the title, is in the past tense once the line after it says what holds now
      refute has_element?(view, "#rule-panel")
      assert has_element?(view, ~s(tr#cx-#{id}.q-denied[data-decision=denied]))
      past = "No rule matched. Enforce mode denied it."
      assert text(view, "#cx-#{id} .q-why-l") == past
      assert text(view, "#cx-#{id} .q-cx-fold") == past
      assert has_element?(view, ~s(#cx-#{id} .q-why-l[title="#{past}"]))
      assert text(view, "#cx-#{id} .q-why-l b") == "No rule matched."
      refute text(view, "#cx-#{id}") =~ "No rule matches"

      # and it gains the line: a rule was added, and this run has not reloaded
      line = text(view, "#cx-#{id}-after")
      assert line =~ "Rule added"
      refute line =~ "Rule changed"

      assert line =~
               "Allowed for this repository in v#{new.version} · of acme/shop by you"

      assert line =~ "The run has not reloaded yet."
      refute line =~ "In force in this run"

      rule =
        target_page_path(scope, "github.example", "acme/shop", "/policy?rule=files.cdn.example")

      assert has_element?(
               view,
               ~s(#cx-#{id}-after a#cx-#{id}-after-rule[href="#{rule}"]),
               "Show the rule"
             )

      # the toast names the change and the version
      html = render(view)
      assert html =~ "files.cdn.example is allowed for acme/shop."
      assert html =~ "Version #{new.version}. Running sessions have it within a heartbeat."
      assert has_element?(view, "#run-drift", "Behind v#{new.version}")

      # only the run's own report makes it "in force in this run"
      report(run, new.digest)
      line = text(view, "#cx-#{id}-after")
      assert line =~ "In force in this run"

      assert line =~
               "Allowed for this repository in v#{new.version} · of acme/shop . The run has reported it."

      refute line =~ "has not reloaded"
      assert has_element?(view, ~s(tr#cx-#{id}.q-denied))
      assert text(view, "#cx-#{id} .q-why-l") == past
      assert has_element?(view, ~s(#cx-#{id} .q-why-l[title="#{past}"]))

      # the timeline's row of the same attempt has no line after it: the present
      {:ok, timeline, _html} =
        live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}")

      assert text(timeline, "#e-5 .q-cx-denied") =~
               "Denied. No rule matches. Enforce mode denies it."

      refute text(timeline, "#e-5 .q-cx-denied") =~ "matched"
    end

    test "a target's path, in the panel and the toast: as a page shows a text a run sent", %{
      conn: conn,
      scope: scope
    } do
      # A target's path may carry a bidirectional override and a zero-width space.
      labels = %{"forge" => "github.example", "repository" => "acme/\u202Eshop\u200B"}
      run = policy_run(scope, labels: labels, egress: [@denied])
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")

      view |> element("#cx-#{id}-allow") |> render_click()
      assert text(view, "#rule-panel") =~ "This repository acme/shop"
      refute view |> element("#rule-panel") |> render() =~ "\u202E"

      view |> form("#rule-panel-form") |> render_submit()
      assert text(view, "#flash-info") =~ "files.cdn.example is allowed for acme/shop."
      refute view |> element("#flash-info") |> render() =~ "\u202E"
    end

    test "a target whose path another system has is named and linked with its system", %{
      conn: conn,
      scope: scope
    } do
      Apiary.RunListFixtures.started_run(scope, Apiary.RunListFixtures.shop("gitlab.example"))
      digest = in_force(scope, nil).digest
      run = policy_run(scope, applied: digest, egress: [@registry, @denied])
      target = target(scope, run)
      run = report(run, digest)
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")

      # The header's link lands on its page, by its public id.
      page = workspace_path(scope, "/targets/#{target.public_id}")
      assert has_element?(view, "#run-target[href='#{page}']")

      view |> element("#cx-#{id}-allow") |> render_click()
      assert text(view, "#rule-panel") =~ "This repository github.example/acme/shop"
      view |> form("#rule-panel-form") |> render_submit()
      new = in_force(scope, target)

      assert render(view) =~ "files.cdn.example is allowed for github.example/acme/shop."
      line = text(view, "#cx-#{id}-after")

      assert line =~
               "Allowed for this repository in v#{new.version} · of github.example/acme/shop by you"

      assert has_element?(
               view,
               ~s(#cx-#{id}-after a[href="#{page}/policy/versions/#{new.version}"])
             )

      assert has_element?(
               view,
               ~s(#cx-#{id}-after a#cx-#{id}-after-rule[href="#{page}/policy?rule=files.cdn.example"]),
               "Show the rule"
             )

      assert text(view, "#run-drift") == "Behind v#{new.version} · github.example/acme/shop"
    end

    test "once the run reloaded and the row's last attempt is allowed by the rule, the line stays",
         %{conn: conn, scope: scope} do
      # denied first; the rule is added; the run reloads and the next attempt is allowed by it
      digest = in_force(scope, nil).digest
      run = policy_run(scope, applied: digest, egress: [@denied, @registry])
      target = target(scope, run)
      {:ok, _} = Policy.allow(scope, target, %{host: "files.cdn.example"})
      new = in_force(scope, target)
      time = DateTime.add(DateTime.utc_now(), -10, :second)

      event_fixture(run, 30, "run.policy_applied", applied(new.digest, ["files.cdn.example"]),
        time: time
      )

      event_fixture(
        run,
        31,
        "run.egress",
        egress_data(%{"host" => "files.cdn.example", "rule" => "files.cdn.example"}),
        time: DateTime.add(time, 1, :second)
      )

      {:ok, run} = Projector.project(run)
      run = report(run, new.digest)
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")

      # the record: one denied, one allowed, the last by the rule
      assert has_element?(view, ~s(tr#cx-#{id}[data-decision=allowed]))
      assert text(view, "#cx-#{id}") =~ "Rule files.cdn.example"
      line = text(view, "#cx-#{id}-after")
      assert line =~ "In force in this run"

      assert line =~ "Allowed for this repository in v#{new.version} · of acme/shop"
      assert line =~ "The run reloaded at #{ApiaryWeb.Format.time(time, seconds: true)}."
      assert text(view, "#cx-#{id}-after a#cx-#{id}-after-rule") == "Show the rule"

      # a row that was never denied is not one a rule answered: it can be denied
      registry = connection_id(run, "registry.example")
      refute has_element?(view, "#cx-#{registry}-after")
      assert has_element?(view, "button#cx-#{registry}-deny.q-act-i")
    end

    test "the line names the reload that carried the rule, whichever message lands first",
         %{conn: conn, scope: scope} do
      digest = in_force(scope, nil).digest
      run = policy_run(scope, applied: digest, egress: [@denied])
      target = target(scope, run)
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")

      {:ok, _} = Policy.allow(scope, target, %{host: "files.cdn.example"})
      new = in_force(scope, target)
      # the page hears of the change first, coalesced; ask for that read at once
      send(view.pid, :policy_flush)
      assert text(view, "#cx-#{id}-after") =~ "has not reloaded yet"

      # the reload and the report land in one batch: the run's row changes, and the
      # events follow, in whichever order the page hears of them
      event_fixture(run, 30, "run.policy_applied", applied(new.digest, ["files.cdn.example"]),
        time: DateTime.utc_now()
      )

      {:ok, run} = Projector.project(run)
      run = report(run, new.digest)
      Runs.broadcast_projected(run, 30, 30)
      # the page coalesces its reads; ask for the read at once, after the messages above
      send(view.pid, :flush)
      render(view)

      line = text(view, "#cx-#{id}-after")
      assert line =~ "In force in this run"
      assert line =~ ~r/The run reloaded at \d\d:\d\d:\d\d\./
    end

    test "a run that takes no policy from here is not promised a reload", %{
      conn: conn,
      run: run,
      scope: scope
    } do
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      view |> element("#cx-#{id}-allow") |> render_click()
      view |> form("#rule-panel-form") |> render_submit()

      line = text(view, "#cx-#{id}-after")
      assert line =~ "Rule added"
      assert line =~ "This run uses its machine's policy and does not take this one."
      refute line =~ "In force"
    end

    test "an ended run has the rule for its next run", %{conn: conn, scope: scope} do
      run = policy_run(scope, egress: [@denied], exit: true)
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      view |> element("#cx-#{id}-allow") |> render_click()
      refute text(view, "#rule-panel-next") =~ "This run"
      view |> form("#rule-panel-form") |> render_submit()

      assert text(view, "#cx-#{id}-after") =~
               "This run has ended; the next run of the repository has it."
    end

    test "denying for the workspace replaces the workspace's rule, and the row stays allowed", %{
      conn: conn,
      scope: scope,
      run: run
    } do
      view = connections(conn, scope, run)
      id = connection_id(run, "registry.example")
      view |> element("#cx-#{id}-deny") |> render_click()

      assert text(view, "#rule-panel") =~
               "Disables the workspace's allow rule here. Other repositories keep it."

      view |> form("#rule-panel-form", %{"for" => "workspace"}) |> render_change()
      assert text(view, "#rule-panel-submit") == "Deny for the workspace"

      assert text(view, "#rule-panel-next") =~
               "Open connections to the host are closed at the reload."

      view |> form("#rule-panel-form") |> render_submit()

      assert Enum.any?(
               Policy.list_rules(scope, nil),
               &(&1.host == "registry.example" and &1.action == "deny")
             )

      assert has_element?(view, ~s(tr#cx-#{id}[data-decision=allowed]))
      assert text(view, "#cx-#{id}-after") =~ "Denied for the workspace"

      assert has_element?(
               view,
               ~s(#cx-#{id}-after a#cx-#{id}-after-rule[href="#{workspace_path(scope)}/policy?rule=registry.example"])
             )
    end

    test "denying a host no rule decides writes the rule, and holds under observe too",
         %{conn: conn, scope: scope} do
      # this run's own policy observes (the mode of its last policy_applied)
      observed = %{"host" => "files.cdn.example", "rule" => "", "mode" => "observe"}
      run = policy_run(scope, egress: [observed], mode: "observe")
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert has_element?(view, "button#cx-#{id}-allow[data-action=allow]")
      view |> element("#cx-#{id}-deny") |> render_click()

      assert text(view, "#rule-panel-title") == "Deny files.cdn.example"
      assert has_element?(view, ~s(#cx-#{id}-allow[aria-expanded=false]))
      assert text(view, "#rule-panel-submit") == "Deny for this repository"

      # A deny holds in either mode: the sentence is the one of enforce, not a promise
      # deferred to the day the mode changes.
      assert text(view, "#rule-panel-next") =~
               "Open connections to the host are closed at the reload."

      refute text(view, "#rule-panel-next") =~ "observes"

      view |> form("#rule-panel-form") |> render_submit()
      target = Runs.fetch_target(scope, "github.example", "acme/shop")
      assert "files.cdn.example" in Policy.effective(scope, target).deny

      assert [%{action: "deny"}] =
               Enum.filter(
                 Policy.list_rules(scope, target),
                 &(&1.host == "files.cdn.example")
               )

      assert text(view, "#cx-#{id}-after") =~ "Denied for this repository"
      # the row was let through, and says so in the past tense above its line
      assert text(view, "#cx-#{id} .q-why-l") == "No rule matched. Observe mode let it through."
    end

    test "what the domain refuses is said in its sentence, and nothing is written", %{
      conn: conn,
      scope: scope
    } do
      # The workspace reaches the host on every path, so no path can be added to it there:
      # the domain refuses.
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})

      run =
        policy_run(scope,
          egress: [
            %{
              "host" => "files.cdn.example",
              "rule" => "files.cdn.example",
              "decision" => "denied",
              "method" => "GET",
              "request_method" => "GET",
              "path" => "/v1/runs/41"
            }
          ]
        )

      {:ok, _} = Policy.deny(scope, target(scope, run), %{host: "files.cdn.example"})
      id = connection_id(run, "files.cdn.example")
      {:ok, connection} = Record.connection(scope, run, id)

      {:error, %Policy.Error{message: sentence}} =
        Policy.rule_from_connection(scope, connection, :allow, :workspace, "/v1/runs/*")

      view = connections(conn, scope, run)
      view |> element("#cx-#{id}-toggle") |> render_click()
      pattern = RunComponents.pattern_id("cx-#{id}", "/v1/runs/{run}")
      view |> element("##{pattern}-allow") |> render_click()
      view |> form("#rule-panel-form", %{"for" => "workspace"}) |> render_change()
      view |> form("#rule-panel-form") |> render_submit()

      assert text(view, "#rule-panel-error") == sentence
      assert has_element?(view, "#rule-panel-error[role=alert]")

      assert [%{action: "allow", paths: nil}] =
               Enum.filter(Policy.list_rules(scope, nil), &(&1.host == "files.cdn.example"))
    end

    test "a locked rule: the owner is told where to change it, and there is no form", %{
      conn: conn,
      run: run,
      scope: scope
    } do
      view = connections(conn, scope, run)
      view |> element("#cx-#{connection_id(run, "bin.paste.example")}-lock") |> render_click()

      assert text(view, "#rule-panel-title") == "bin.paste.example stays denied"
      refute has_element?(view, "#rule-panel-form")
      refute has_element?(view, "#rule-panel-submit")

      refusal = text(view, "#rule-panel-refusal")
      assert refusal =~ "A locked workspace rule denies *.paste.example ."
      assert refusal =~ "so no rule added here would change what happens."

      assert refusal =~
               "Locked by #{String.upcase(String.first(scope.user.email))} #{scope.user.email} (you) on "

      assert refusal =~ "You can change or unlock it on the workspace's policy page."

      assert has_element?(
               view,
               ~s(#rule-panel-locked-rule[href="#{workspace_path(scope)}/policy?rule=%2A.paste.example"])
             )

      # Close takes the focus as it opens.
      assert has_element?(
               view,
               "#rule-panel[data-kind=refusal] #rule-panel-close[data-autofocus]",
               "Close"
             )

      view |> element("#rule-panel-close") |> render_click()
      refute has_element?(view, "#rule-panel")
    end

    test "a member's refusal says who may change the lock: the core's words, or an edition's sentence",
         %{scope: scope, run: run} do
      %{user: member} = member_fixture(scope, :member)
      conn = log_in_user(build_conn(), member)
      paste = connection_id(run, "bin.paste.example")

      refusal = fn ->
        view = connections(conn, scope, run)
        view |> element("#cx-#{paste}-lock") |> render_click()
        text(view, "#rule-panel-refusal")
      end

      core = refusal.()
      assert String.ends_with?(core, ". Only an owner can change or unlock it.")

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.LockWorded)
      sentence = Apiary.EditionStubs.LockWorded.sentence()

      assert refusal.() ==
               String.replace_suffix(core, "Only an owner can change or unlock it.", sentence)
    end

    test "a member sees the padlock and the refusal, and can allow what is not locked", %{
      scope: scope,
      run: run
    } do
      %{user: member} = member_fixture(scope, :member)
      conn = log_in_user(build_conn(), member)
      view = connections(conn, scope, run)

      paste = connection_id(run, "bin.paste.example")
      assert has_element?(view, "button#cx-#{paste}-lock .hero-lock-closed-micro")
      view |> element("#cx-#{paste}-lock") |> render_click()
      assert text(view, "#rule-panel-refusal") =~ "Only an owner can change or unlock it."
      refute text(view, "#rule-panel-refusal") =~ "You can change"
      view |> element("#rule-panel-close") |> render_click()

      cdn = connection_id(run, "files.cdn.example")
      view |> element("#cx-#{cdn}-allow") |> render_click()
      view |> form("#rule-panel-form") |> render_submit()
      assert [%{host: "files.cdn.example"}] = Policy.list_rules(scope, target(scope, run))
    end
  end

  describe "the line after a rule that was changed" do
    @denied_by_rule %{
      "host" => "files.cdn.example",
      "decision" => "denied",
      "rule" => "files.cdn.example",
      "outcome" => "refused"
    }
    @allowed_by_rule %{"host" => "files.cdn.example", "rule" => "files.cdn.example"}

    test "a deny rule changed to allow says Rule changed on the denied row", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.deny(scope, nil, %{host: "files.cdn.example"})
      run = policy_run(scope, egress: [@denied_by_rule])
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})

      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert has_element?(view, ~s(tr#cx-#{id}[data-decision=denied]))
      assert text(view, "#cx-#{id}-after .badge") == "Rule changed"

      assert text(view, "#cx-#{id}-after") =~
               "Rule changed Allowed for the workspace in v3 · of the workspace's policy by you"

      refute text(view, "#cx-#{id}-after") =~ "Rule added"
    end

    test "a rule another person changed names them by their letter, the address its hint",
         %{conn: conn, scope: scope} do
      admin = member_fixture(scope, :admin)
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})
      run = policy_run(scope, egress: [@allowed_by_rule])
      {:ok, _} = Policy.deny(admin.scope, nil, %{host: "files.cdn.example"})

      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      letter = String.upcase(String.first(admin.user.email))

      assert text(view, "#cx-#{id}-after") =~
               "Denied for the workspace in v3 · of the workspace's policy by " <>
                 "#{letter} #{admin.user.email} "

      assert has_element?(view, ~s{#cx-#{id}-after abbr[data-tip="#{admin.user.email}"]})
    end

    test "an allow rule changed to deny says Rule changed", %{conn: conn, scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})
      run = policy_run(scope, egress: [@allowed_by_rule])
      {:ok, _} = Policy.deny(scope, nil, %{host: "files.cdn.example"})

      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert has_element?(view, ~s(tr#cx-#{id}[data-decision=allowed]))
      assert text(view, "#cx-#{id}-after .badge") == "Rule changed"

      assert text(view, "#cx-#{id}-after") =~
               "Rule changed Denied for the workspace in v3 · of the workspace's policy by you"
    end

    test "the newest change decides: a rule added in v2 whose paths changed in v3", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})
      run = policy_run(scope, egress: [@denied, @allowed_by_rule])
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example", paths: ["/v1/*"]})

      # the history's newest page, newest first
      assert [{"rule_changed", 3}, {"rule_added", 2}] =
               for(
                 change <- Policy.list_changes(scope, nil, 1).items,
                 change.subject == "files.cdn.example",
                 do: {change.action, change.version_after}
               )

      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert text(view, "#cx-#{id}-after .badge") == "Rule changed"

      assert text(view, "#cx-#{id}-after") =~
               "Rule changed Allowed for the workspace in v3 · of the workspace's policy by you"
    end

    test "a denied row with no rule, which a changed rule now allows, gives its reason in the past tense",
         %{conn: conn, scope: scope} do
      run = policy_run(scope, egress: [@denied])
      {:ok, _} = Policy.deny(scope, nil, %{host: "files.cdn.example"})
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})

      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert text(view, "#cx-#{id}-after .badge") == "Rule changed"
      past = "No rule matched. Enforce mode denied it."
      assert text(view, "#cx-#{id} .q-why-l") == past
      assert text(view, "#cx-#{id} .q-cx-fold") == past
      assert has_element?(view, ~s(#cx-#{id} .q-why-l[title="#{past}"]))
    end

    test "once the run has the changed rule, the line says In force in this run", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Policy.deny(scope, nil, %{host: "files.cdn.example"})
      digest = in_force(scope, nil).digest
      run = policy_run(scope, applied: digest, egress: [@denied_by_rule])
      {:ok, _} = Policy.allow(scope, nil, %{host: "files.cdn.example"})
      run = report(run, in_force(scope, nil).digest)

      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      assert text(view, "#cx-#{id}-after .badge") == "In force in this run"
      assert text(view, "#cx-#{id}-after") =~ "Allowed for the workspace in v3"
      refute text(view, "#cx-#{id}-after") =~ "Rule changed"
    end
  end

  describe "the panel says what the chosen scope will get" do
    @pathed %{
      "host" => "api.pathed.example",
      "path" => "/v2/x",
      "request_method" => "GET",
      "decision" => "denied",
      "rule" => "api.pathed.example",
      "outcome" => "refused"
    }

    test "a host row's Allow writes a rule for the host on every path, though it is held to paths",
         %{conn: conn, scope: scope} do
      enforce(scope)
      run = policy_run(scope, egress: [@pathed])
      target = target(scope, run)
      {:ok, _} = Policy.allow(scope, target, %{host: "api.pathed.example", paths: ["/ok/*"]})

      view = connections(conn, scope, run)
      id = connection_id(run, "api.pathed.example")
      view |> element("#cx-#{id}-allow") |> render_click()

      assert text(view, "#rule-panel-title") == "Allow api.pathed.example"
      refute has_element?(view, "#rule-panel-what-set")
      assert text(view, "#rule-panel-submit") == "Allow for this repository"

      view |> form("#rule-panel-form") |> render_submit()

      assert [%{host: "api.pathed.example", action: "allow", paths: nil}] =
               Policy.list_rules(scope, target)

      assert render(view) =~ "api.pathed.example is allowed for acme/shop."
    end

    test "a pattern's Allow writes its path up to its first id, then *", %{
      conn: conn,
      scope: scope
    } do
      enforce(scope)
      run = policy_run(scope, egress: [%{@pathed | "path" => "/v2/runs/41/x"}])
      target = target(scope, run)
      {:ok, _} = Policy.allow(scope, target, %{host: "api.pathed.example", paths: ["/ok/*"]})

      view = connections(conn, scope, run)
      id = connection_id(run, "api.pathed.example")
      view |> element("#cx-#{id}-toggle") |> render_click()
      pattern = RunComponents.pattern_id("cx-#{id}", "/v2/runs/{run}/x")
      assert has_element?(view, "button##{pattern}-allow[aria-label='Allow /v2/runs/*']")
      refute has_element?(view, "##{pattern}-deny")

      view |> element("##{pattern}-allow") |> render_click()
      assert has_element?(view, "##{pattern}-panel #rule-panel")
      refute has_element?(view, "#cx-#{id}-panel")
      assert has_element?(view, "##{pattern}-allow[aria-expanded=true]")
      assert has_element?(view, "#cx-#{id}-allow[aria-expanded=false]")

      assert text(view, "#rule-panel-title") == "Allow on api.pathed.example"

      assert text(view, "#rule-panel-what") =~
               "This path /v2/runs/* is added to the paths in force"

      # the workspace holds the host to no path and does not allow it: no path of it is
      view |> form("#rule-panel-form", %{"for" => "workspace"}) |> render_change()
      assert text(view, "#rule-panel-title") == "Allow on api.pathed.example"
      assert text(view, "#rule-panel-what-set") =~ "none, so no path is allowed"

      view |> form("#rule-panel-form", %{"for" => "target"}) |> render_change()
      view |> form("#rule-panel-form") |> render_submit()

      assert [%{paths: ["/ok/*", "/v2/runs/*"]}] = Policy.list_rules(scope, target)
      assert render(view) =~ "/v2/runs/* on api.pathed.example is allowed for acme/shop."

      # the path is now held: the pattern offers its Deny, which takes it out again
      refute has_element?(view, "##{pattern}-allow")
      view |> element("##{pattern}-deny") |> render_click()
      assert text(view, "#rule-panel-title") == "Deny on api.pathed.example"
      view |> form("#rule-panel-form") |> render_submit()

      assert [%{paths: ["/ok/*"]}] = Policy.list_rules(scope, target)
    end

    test "a pattern's Allow on a row a rule just answered is sent", %{conn: conn, scope: scope} do
      enforce(scope)
      run = policy_run(scope, egress: [%{@pathed | "path" => "/b/1"}])
      target = target(scope, run)
      {:ok, _} = Policy.allow(scope, target, %{host: "api.pathed.example", paths: ["/a/*"]})

      # The run's last attempt to the host is on /a/1, which the rule allows.
      event_fixture(
        run,
        40,
        "run.egress",
        egress_data(%{
          "host" => "api.pathed.example",
          "path" => "/a/1",
          "request_method" => "GET",
          "decision" => "allowed",
          "rule" => "api.pathed.example",
          "path_rule" => "/a/*"
        })
      )

      {:ok, run} = Projector.project(run)
      view = connections(conn, scope, run)

      id =
        Repo.one!(
          from c in Connection, where: c.run_id == ^run.id and c.path == "/a/1", select: c.id
        )

      # the row is answered: its line says so
      assert has_element?(view, "#cx-#{id}-after")
      view |> element("#cx-#{id}-toggle") |> render_click()
      pattern = RunComponents.pattern_id("cx-#{id}", "/b/{b}")
      view |> element("##{pattern}-allow") |> render_click()
      view |> form("#rule-panel-form") |> render_submit()

      assert [%{paths: ["/a/*", "/b/*"]}] = Policy.list_rules(scope, target)
    end

    test "a crafted open of a pattern not among the open host's, or naming a path, opens and writes nothing",
         %{conn: conn, scope: scope} do
      enforce(scope)
      run = policy_run(scope, egress: [%{@pathed | "path" => "/v2/runs/41/x"}])
      view = connections(conn, scope, run)
      id = connection_id(run, "api.pathed.example")
      open_pattern = &render_hook(view, "rule_open", Map.put(&1, "id", id))

      # The host is closed: none of its patterns is open.
      open_pattern.(%{"action" => "allow", "pattern" => "/v2/runs/{run}/x"})
      refute has_element?(view, "#rule-panel")

      view |> element("#cx-#{id}-toggle") |> render_click()

      for crafted <- [
            %{"action" => "allow", "pattern" => "/v2/*"},
            %{"action" => "allow", "pattern" => "/*"},
            %{"action" => "allow", "pattern" => "/v2/runs/{run}/x", "path" => "/*"},
            %{"action" => "deny", "pattern" => "/v2/runs/{run}/x"}
          ] do
        open_pattern.(crafted)
        refute has_element?(view, "#rule-panel"), inspect(crafted)
      end

      render_hook(view, "rule_submit", %{})
      assert Policy.list_rules(scope, target(scope, run)) == []
    end

    test "a host a locked rule decides has no pattern Allow or Deny, and a crafted one opens nothing",
         %{conn: conn, scope: scope} do
      enforce(scope)
      {:ok, rule} = Policy.deny(scope, nil, %{host: "api.pathed.example"})
      {:ok, _} = Policy.lock(scope, rule)
      run = policy_run(scope, egress: [%{@pathed | "path" => "/v2/runs/41/x"}])
      view = connections(conn, scope, run)
      id = connection_id(run, "api.pathed.example")
      assert has_element?(view, "#cx-#{id}-lock")

      view |> element("#cx-#{id}-toggle") |> render_click()
      assert has_element?(view, "##{RunComponents.pattern_id("cx-#{id}", "/v2/runs/{run}/x")}")
      refute has_element?(view, "#cx-#{id}-paths button")

      render_hook(view, "rule_open", %{
        "id" => id,
        "action" => "allow",
        "pattern" => "/v2/runs/{run}/x"
      })

      refute has_element?(view, "#rule-panel")
      assert Policy.list_rules(scope, target(scope, run)) == []
    end

    test "a pattern with no id writes its whole path; closing the host closes its panel", %{
      conn: conn,
      scope: scope
    } do
      enforce(scope)
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.pathed.example", paths: ["/v1/*"]})
      run = policy_run(scope, egress: [@pathed])
      view = connections(conn, scope, run)
      id = connection_id(run, "api.pathed.example")
      view |> element("#cx-#{id}-toggle") |> render_click()
      pattern = RunComponents.pattern_id("cx-#{id}", "/v2/x")

      view |> element("##{pattern}-allow") |> render_click()
      assert text(view, "#rule-panel-what") =~ "This path /v2/x is added"
      view |> element("#cx-#{id}-toggle") |> render_click()
      refute has_element?(view, "#rule-panel")

      view |> element("#cx-#{id}-toggle") |> render_click()
      view |> element("##{pattern}-allow") |> render_click()
      view |> form("#rule-panel-form") |> render_submit()

      assert [%{paths: ["/v1/*", "/v2/x"]}] = Policy.list_rules(scope, target(scope, run))
      assert render(view) =~ "/v2/x on api.pathed.example is allowed for acme/shop."
    end
  end

  describe "a panel that the policy moved under" do
    setup %{scope: scope} do
      enforce(scope)
      %{run: policy_run(scope, egress: [@denied])}
    end

    test "is not sent: a deny made meanwhile is not overwritten by a stale Allow", %{
      conn: conn,
      scope: scope,
      run: run
    } do
      target = target(scope, run)
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      view |> element("#cx-#{id}-allow") |> render_click()

      {:ok, _} = Policy.deny(scope, target, %{host: "files.cdn.example"})
      # sent before the page has read the change
      view |> form("#rule-panel-form") |> render_submit()

      assert [%{host: "files.cdn.example", action: "deny"}] = Policy.list_rules(scope, target)
      refute has_element?(view, "#rule-panel")
      assert render(view) =~ "The policy changed; look at the row again."
    end

    test "closes when the change arrives: a locked deny is not turned into a locked allow", %{
      conn: conn,
      scope: scope,
      run: run
    } do
      view = connections(conn, scope, run)
      id = connection_id(run, "files.cdn.example")
      view |> element("#cx-#{id}-allow") |> render_click()
      view |> form("#rule-panel-form", %{"for" => "workspace"}) |> render_change()

      {:ok, rule} = Policy.deny(scope, nil, %{host: "files.cdn.example"})
      {:ok, _} = Policy.lock(scope, rule)
      heard_policy_change(view, scope)

      refute has_element?(view, "#rule-panel")
      assert render(view) =~ "The policy changed; look at the row again."
      assert has_element?(view, "button#cx-#{id}-lock .hero-lock-closed-micro")

      # and a crafted send with nothing open changes nothing
      render_submit(view, "rule_submit", %{"for" => "workspace"})

      assert [%{action: "deny", locked: true}] =
               Enum.filter(Policy.list_rules(scope, nil), &(&1.host == "files.cdn.example"))
    end

    test "a member's crafted send against a locked host changes nothing", %{
      scope: scope,
      run: run
    } do
      {:ok, rule} = Policy.deny(scope, nil, %{host: "files.cdn.example"})
      {:ok, _} = Policy.lock(scope, rule)
      %{user: member} = member_fixture(scope, :member)
      view = connections(log_in_user(build_conn(), member), scope, run)
      id = connection_id(run, "files.cdn.example")

      # the padlock opens the refusal, which has nothing to send
      view |> element("#cx-#{id}-lock") |> render_click()
      render_change(view, "rule_change", %{"for" => "workspace"})
      render_submit(view, "rule_submit", %{"for" => "workspace"})
      render_click(view, "rule_open", %{"id" => id, "action" => "allow"})
      render_submit(view, "rule_submit", %{"for" => "target"})

      assert [%{action: "deny", locked: true}] =
               Enum.filter(Policy.list_rules(scope, nil), &(&1.host == "files.cdn.example"))

      assert Policy.list_rules(scope, target(scope, run)) == []
    end
  end

  describe "the organisation keys of the row's events" do
    test "a connection of another workspace is not found, whatever the event names", %{
      conn: conn,
      scope: scope
    } do
      enforce(scope)
      run = policy_run(scope, egress: [@denied])

      other = scope_fixture()
      enforce(other)
      theirs = policy_run(other, egress: [@denied])
      their_id = connection_id(theirs, "files.cdn.example")

      view = connections(conn, scope, run)

      for action <- ~w(allow deny) do
        render_click(view, "rule_open", %{"id" => their_id, "action" => action})
        refute has_element?(view, "#rule-panel")
      end

      # crafted events with no panel open, or with values that are not what is asked for
      render_click(view, "rule_submit", %{"for" => "workspace"})
      render_change(view, "rule_change", %{"for" => "workspace"})
      render_click(view, "rule_open", %{"id" => %{"a" => 1}, "action" => "allow"})

      render_click(view, "rule_open", %{
        "id" => connection_id(run, "files.cdn.example"),
        "action" => "lock"
      })

      refute has_element?(view, "#rule-panel")

      assert Policy.list_rules(scope, nil) |> Enum.map(& &1.host) == ["registry.example"]
      assert Policy.list_rules(other, nil) |> Enum.map(& &1.host) == ["registry.example"]

      assert Record.connection(scope, run, their_id) == :error
      assert Runs.fetch_connection(scope, their_id) == :error
      assert Record.connection(scope, run, "not-a-uuid") == :error
      assert {:ok, %Connection{}} = Runs.fetch_connection(other, their_id)
    end

    test "a row asks only for its rule option: the wall's row opens nothing", %{
      conn: conn,
      scope: scope
    } do
      enforce(scope)
      run = policy_run(scope, egress: [@denied, @wall])
      view = connections(conn, scope, run)

      # the wall's row has no rule option; a denied row no rule decides can be denied
      render_click(view, "rule_open", %{
        "id" => connection_id(run, "169.254.169.254"),
        "action" => "deny"
      })

      render_click(view, "rule_open", %{
        "id" => connection_id(run, "169.254.169.254"),
        "action" => "allow"
      })

      refute has_element?(view, "#rule-panel")
    end
  end
end

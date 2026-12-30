defmodule ApiaryWeb.WorkspaceLive.OverviewWithoutSecurityTest do
  # Not async: `@tag with_features:` switches the features of the whole node.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.RunEventsFixtures
  import Apiary.RunListFixtures

  alias Apiary.Policy
  alias ApiaryWeb.UserAuth

  setup :register_and_log_in_user

  setup do
    Application.put_env(:apiary, ApiaryWeb.WorkspaceLive.Overview,
      coalesce: 3_600_000,
      refresh: 3_600_000
    )

    :ok
  end

  # A workspace whose runs the policy would have something to say of: a denied destination,
  # under the machines' own policies, and a lost run.
  defp record(scope) do
    started_run(scope, shop(),
      egress: [%{"host" => "files.cdn.example", "decision" => "denied", "rule" => ""}]
    )

    now = DateTime.utc_now()

    run_fixture(scope, %{
      state: "lost",
      about_title: "nightly-mirror",
      started_at: DateTime.add(now, -7200, :second),
      last_heartbeat_at: DateTime.add(now, -3600, :second),
      lost_at: DateTime.add(now, -3000, :second),
      heartbeat_interval_seconds: 30
    })
  end

  defp open(conn, scope) do
    {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
    render_async(view, 5_000)
    view
  end

  defp subscribed_to_policy?(view, scope) do
    Policy.topic(scope.workspace.id) in Registry.keys(Apiary.PubSub, view.pid)
  end

  # The tables the policy keeps, its history in the audit trail's. Every query made by
  # this test, the page it opens and the page's tasks is heard (they carry the test in
  # `$callers`); nothing else is.
  @policy_tables ~w(policy_rules audit_entries run_configurations)

  defp policy_reads(fun) do
    handler = {__MODULE__, make_ref()}
    test = self()
    agent = start_supervised!({Agent, fn -> [] end})

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        ours? = test in [self() | Process.get(:"$callers", [])]

        if ours? and metadata[:source] in @policy_tables,
          do: Agent.update(agent, &[metadata.source | &1])
      end,
      nil
    )

    try do
      result = fun.()
      {result, Agent.get(agent, & &1)}
    after
      :telemetry.detach(handler)
    end
  end

  describe "with security off" do
    @describetag with_features: [:observability]

    test "the sidebar has no Policy entry and no mode word, on every page", %{
      conn: conn,
      scope: scope
    } do
      for path <- [workspace_path(scope), workspace_path(scope, "/runs")] do
        {:ok, view, _html} = live(conn, path)

        for key <- ~w(overview runs network settings),
            do: assert(has_element?(view, "#nav-#{key}"))

        # Guard holds Network access alone: the record of it.
        assert has_element?(view, "#nav-group-guard #nav-network")

        refute has_element?(view, "#nav-policy")
        refute has_element?(view, "#nav-policy-mode")
        refute has_element?(view, "#sidebar a[href^='#{workspace_path(scope, "/policy")}']")
      end
    end

    test "the sidebar's counts carry no mode, and no page follows the policy", %{
      conn: conn,
      scope: scope
    } do
      counts = UserAuth.nav_counts(scope)
      assert Map.has_key?(counts, :alive)
      refute Map.has_key?(counts, :keys)
      refute Map.has_key?(counts, :mode)
      refute Map.has_key?(counts, :own_modes)

      record(scope)
      view = open(conn, scope)
      refute subscribed_to_policy?(view, scope)

      {:ok, nodes, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/machines")
      refute subscribed_to_policy?(nodes, scope)
    end

    test "the overview is a page that never had a policy", %{conn: conn, scope: scope} do
      record(scope)
      {view, reads} = policy_reads(fn -> open(conn, scope) end)
      html = render(view)

      assert reads == []
      refute has_element?(view, "a[href^='#{workspace_path(scope, "/policy")}']")
      refute html =~ ~r/polic/i
      refute html =~ ~r/\b(enforce|observe)\b/i
      assert has_element?(view, "#overview-runs strong", "2")
    end
  end

  describe "with security on" do
    @describetag with_features: [:observability, :security]
    @describetag needs: :security

    test "the same workspace has the Policy entry and its mode", %{conn: conn, scope: scope} do
      record(scope)
      view = open(conn, scope)

      assert has_element?(view, "#nav-policy[href='#{workspace_path(scope, "/policy")}']")
      assert Map.has_key?(UserAuth.nav_counts(scope), :mode)
    end
  end
end

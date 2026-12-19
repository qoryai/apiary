defmodule Apiary.Policy.ActivityTest do
  # Not async: one test sets the cap in the application environment, which is global.
  use Apiary.DataCase, async: false

  # The security policy: left out of a run without the security feature.
  @moduletag needs: :security

  import Apiary.ConnectionsFixtures, only: [ready_release!: 3]
  import Apiary.DescriptionFixtures, only: [tracker_description: 1]
  import Apiary.OrganisationsFixtures

  import Apiary.RunEventsFixtures,
    only: [
      egress_data: 1,
      event_fixture: 5,
      run_fixture: 1,
      started_data: 1,
      tool_invocation_data: 1
    ]

  import Apiary.RunListFixtures

  alias Apiary.{Connections, ModelChoicesFixtures, Policy}
  alias Apiary.Policy.{Activity, Rule}
  alias Apiary.Runs.{RunApi, Target}

  @site %{"forge" => "github.example", "repository" => "acme/site"}
  @docs %{"forge" => "github.example", "repository" => "acme/docs"}

  defp allowed(host, extra \\ %{}),
    do: Map.merge(%{"host" => host, "decision" => "allowed"}, extra)

  defp denied(host, extra \\ %{}), do: Map.merge(%{"host" => host, "decision" => "denied"}, extra)
  defp since, do: DateTime.add(DateTime.utc_now(), -7, :day)

  setup do
    %{scope: scope} = sign_up_fixture()

    site =
      started_run(scope, @site,
        egress: [
          allowed("api.example"),
          allowed("api.example"),
          allowed("x.cdn.example"),
          allowed("new.example"),
          allowed("git.example", %{"path" => "/acme/site.git/info/refs"}),
          allowed("git.example", %{"path" => "/acme/site.git/git-receive-pack"}),
          denied("ads.example"),
          denied("ads.example"),
          denied("mcp.example")
        ]
      )

    docs = started_run(scope, @docs, egress: [allowed("new.example"), allowed("mcp.example")])
    _plain = started_run(scope, %{}, egress: [allowed("new.example"), denied("other.example")])

    target = Repo.get!(Target, site.target_id)
    {:ok, api} = Policy.allow(scope, nil, %{host: "api.example"})
    {:ok, cdn} = Policy.allow(scope, nil, %{host: "*.cdn.example"})
    {:ok, ads} = Policy.deny(scope, nil, %{host: "ads.example"})

    {:ok, git} =
      Policy.allow(scope, nil, %{host: "git.example", paths: ["/acme/site.git/info/refs"]})

    {:ok, mcp} = Policy.allow(scope, target, %{host: "mcp.example"})

    %{scope: scope, target: target, docs: Repo.get!(Target, docs.target_id)}
    |> Map.merge(%{api: api, cdn: cdn, ads: ads, git: git, mcp: mcp})
  end

  describe "uncovered/2 on the hosts enforce does not deny" do
    @describetag needs: [:security, :secrets]

    @runtime_host "api.anthropic.com"
    @integration_host "api.tracker.example"
    @provider_host "api.deepseek.com"

    setup %{scope: scope} do
      release =
        ready_release!(
          scope,
          tracker_description(%{
            "name" => "tracker",
            "egress_hosts" => [@integration_host],
            "roles" => %{
              "credential" => %{"argument" => "[A-Z]+", "hosts" => [@integration_host]}
            }
          }),
          "codeberg.org/northwind/tracker"
        )

      {:ok, _integration} = Connections.create_integration(scope, release.id, %{})

      {:ok, provider} =
        Connections.create_provider(scope, %{
          provider: "deepseek",
          keys: [%{value_id: "main", value: "sk-example-model-key-0123456789"}]
        })

      {:ok, _choice} =
        ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: provider.public_id})

      :ok
    end

    defp uncovered_on(scope, hosts) do
      {:ok, destinations} = Policy.uncovered(scope, since())
      for %{host: host} = destination <- destinations, host in hosts, do: {host, destination.path}
    end

    test "a runtime's, an integration's and a provider's host are out, a host with no rule stays",
         %{scope: scope} do
      hosts = [@runtime_host, @integration_host, @provider_host, "cdn.example"]
      started_run(scope, %{}, egress: Enum.map(hosts, &allowed/1))

      assert uncovered_on(scope, hosts) == [{"cdn.example", nil}]
    end

    test "a saved rule's paths on a runtime's host do not count: the document has none",
         %{scope: scope} do
      Repo.insert!(%Rule{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        kind: "host",
        action: "allow",
        host: @runtime_host,
        paths: ["/v1/*"],
        locked: false
      })

      started_run(scope, %{}, egress: [allowed(@runtime_host, %{"path" => "/v2/messages"})])

      assert uncovered_on(scope, [@runtime_host]) == []
    end

    test "a rule's paths on an integration's host still count: the document has them",
         %{scope: scope} do
      {:ok, _rule} = Policy.allow(scope, nil, %{host: @integration_host, paths: ["/rest/*"]})

      started_run(scope, %{},
        egress: [
          allowed(@integration_host, %{"path" => "/rest/tickets"}),
          allowed(@integration_host, %{"path" => "/admin"})
        ]
      )

      assert uncovered_on(scope, [@integration_host]) == [{@integration_host, "/admin"}]
    end

    test "a *. allow held to paths holds a provider's host, and leaves an integration's alone",
         %{scope: scope} do
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "*.deepseek.com", paths: ["/v1/*"]})
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "*.tracker.example", paths: ["/v1/*"]})

      started_run(scope, %{},
        egress: [
          allowed(@provider_host, %{"path" => "/v1/messages"}),
          allowed(@provider_host, %{"path" => "/admin"}),
          allowed(@integration_host, %{"path" => "/admin"})
        ]
      )

      assert uncovered_on(scope, [@provider_host, @integration_host]) ==
               [{@provider_host, "/admin"}]
    end

    test "an attempt denied on such a host stays in the denied list and the summary",
         %{scope: scope} do
      started_run(scope, %{}, egress: [denied(@runtime_host), denied(@integration_host)])

      {:ok, destinations} = Policy.denied_destinations(scope, since())
      hosts = Enum.map(destinations, & &1.host)
      assert @runtime_host in hosts
      assert @integration_host in hosts

      assert {:ok, %{denied: 6}} = Policy.denied_summary(scope, since())
    end
  end

  describe "uncovered/2" do
    test "what was let through and no rule of the run's target covers, most attempts first",
         ctx do
      assert {:ok, [new, push, mcp]} = Policy.uncovered(ctx.scope, since())

      assert %{host: "new.example", path: nil, attempts: 3, runs: 3, last_seen_at: %DateTime{}} =
               new

      assert Enum.map(new.targets, & &1.path) == ["acme/docs", "acme/site"]

      # A host held to paths: the path no entry matches is the destination.
      assert %{host: "git.example", path: "/acme/site.git/git-receive-pack", attempts: 1} = push

      # Allowed in acme/site by its own rule, uncovered in acme/docs.
      assert %{host: "mcp.example", runs: 1, targets: [%{path: "acme/docs"}]} = mcp
    end

    test "leaves out a request to the run API: enforce adds no block to it" do
      %{scope: scope} = sign_up_fixture()

      run =
        started_run(scope, @site,
          egress: [
            allowed(RunApi.placeholder(), %{"port" => 80, "rule" => RunApi.rule()}),
            allowed(RunApi.placeholder(), %{"port" => 80, "rule" => RunApi.rule()}),
            allowed("new.example")
          ]
        )

      target = Repo.get!(Target, run.target_id)

      assert {:ok, [%{host: "new.example", attempts: 1}]} = Policy.uncovered(scope, since())
      assert {:ok, [%{host: "new.example"}]} = Policy.uncovered(scope, target, since())

      assert {:ok, %{uncovered: [%{host: "new.example"}]}} =
               Policy.overview_activity(scope, since(), since())
    end

    test "nothing older than since, and :unavailable beyond the cap", ctx do
      assert {:ok, []} =
               Policy.uncovered(ctx.scope, DateTime.add(DateTime.utc_now(), 60, :second))

      assert :unavailable = Activity.uncovered(ctx.scope, nil, since(), cap: 3)
      assert :unavailable = Activity.denied_summary(ctx.scope, since(), cap: 3)
      assert :unavailable = Activity.rule_activity(ctx.scope, nil, since(), cap: 3)
      assert {:ok, [_ | _]} = Activity.uncovered(ctx.scope, nil, since(), cap: 100)
    end
  end

  describe "the stack proxy's connections" do
    test "count in none of the lists: the rules decide none of them", ctx do
      stack = %{"channel" => "stack"}
      {:ok, before_uncovered} = Policy.uncovered(ctx.scope, since())
      {:ok, before_denied} = Policy.denied_destinations(ctx.scope, since())
      before_summary = Activity.denied_summary(ctx.scope, since())
      before_rules = Activity.rule_activity(ctx.scope, nil, since())

      started_run(ctx.scope, @site,
        egress: [
          allowed("harness.example", stack),
          allowed("new.example", stack),
          denied("ads.example", stack),
          denied("blocked.example", Map.put(stack, "rule", ""))
        ]
      )

      assert Policy.uncovered(ctx.scope, since()) == {:ok, before_uncovered}
      assert Policy.denied_destinations(ctx.scope, since()) == {:ok, before_denied}
      assert Activity.denied_summary(ctx.scope, since()) == before_summary
      assert Activity.rule_activity(ctx.scope, nil, since()) == before_rules
    end
  end

  describe "denied_destinations/2" do
    test "the denied destinations today's rules still do not allow, most denied first", ctx do
      # ads.example is denied by a workspace rule; mcp.example is allowed in acme/site by
      # its own rule, so its denial is a fact of the past; other.example has no rule.
      assert {:ok, [ads, other]} = Policy.denied_destinations(ctx.scope, since())

      assert %{host: "ads.example", port: 443, path: "", denied: 2, runs: 1, held: false} = ads
      assert ads.locked == nil
      assert Enum.map(ads.targets, & &1.path) == ["acme/site"]
      assert %{host: "other.example", denied: 1, runs: 1, targets: []} = other

      # A locked deny is named, so the page can say that only an owner changes it.
      {:ok, _} = Policy.lock(ctx.scope, ctx.ads)

      assert {:ok, [%{host: "ads.example", locked: "ads.example"} | _]} =
               Policy.denied_destinations(ctx.scope, since())

      # Allowed since: the row leaves.
      {:ok, _} = Policy.allow(ctx.scope, nil, %{host: "other.example"})
      assert {:ok, [%{host: "ads.example"}]} = Policy.denied_destinations(ctx.scope, since())

      assert {:ok, []} =
               Policy.denied_destinations(
                 ctx.scope,
                 DateTime.add(DateTime.utc_now(), 60, :second)
               )

      assert :unavailable = Activity.denied_destinations(ctx.scope, since(), cap: 3)
    end
  end

  describe "tool invocations" do
    test "a destination let through names the tool of its tool invocation, a denied one the tool whose host it was for" do
      %{scope: scope} = sign_up_fixture()

      refused =
        tool_invocation_data(%{
          "path" => "/media/acme/other/checkout.png",
          "path_rule" => "",
          "decision" => "denied",
          "outcome" => "refused"
        })

      started_run(scope, @site,
        egress: [tool_invocation_data(%{}), refused, allowed("api.example")]
      )

      assert {:ok, uncovered} = Policy.uncovered(scope, since())

      assert %{tool: "files", path: nil} =
               Enum.find(uncovered, &(&1.host == "files.tools.internal"))

      assert %{tool: nil} = Enum.find(uncovered, &(&1.host == "api.example"))

      assert {:ok, [denied]} = Policy.denied_destinations(scope, since())

      assert %{
               host: "files.tools.internal",
               path: "/media/acme/other/checkout.png",
               tool: "files",
               denied: 1
             } = denied
    end
  end

  describe "a tool's host in the lists" do
    test "a destination names its tool when any request to it did, the refused one included" do
      %{scope: scope} = sign_up_fixture()
      call = tool_invocation_data(%{})

      # Two calls handed to the tool, then one on the same path a path rule refused.
      refused =
        tool_invocation_data(%{"path_rule" => "", "decision" => "denied", "outcome" => "refused"})
        |> Map.delete("status")

      started_run(scope, @site, egress: [call, call, refused])

      assert {:ok, [uncovered]} = Policy.uncovered(scope, since())
      assert %{host: "files.tools.internal", tool: "files", attempts: 2} = uncovered

      # The refusal shows as a denied request to that tool.
      assert {:ok, [denied]} = Policy.denied_destinations(scope, since())

      assert %{
               host: "files.tools.internal",
               path: "/media/acme/shop/checkout.png",
               tool: "files",
               denied: 1
             } = denied
    end

    test "a destination whose only request with the tool was refused still names the tool" do
      %{scope: scope} = sign_up_fixture()

      refused =
        tool_invocation_data(%{"path_rule" => "", "decision" => "denied", "outcome" => "refused"})
        |> Map.delete("status")

      started_run(scope, @site, egress: [refused])

      assert {:ok, []} = Policy.uncovered(scope, since())
      assert {:ok, [%{tool: "files", denied: 1}]} = Policy.denied_destinations(scope, since())
    end

    test "an address in another form than a.b.c.d is covered by no rule" do
      %{scope: scope} = sign_up_fixture()

      started_run(scope, @site,
        egress: [
          allowed("10.0.0.12"),
          allowed("10.0.0.012"),
          allowed("167772172"),
          allowed("0xa.0.0.12"),
          allowed("::ffff:10.0.0.12"),
          allowed("[::ffff:10.0.0.12]")
        ]
      )

      {:ok, _} = Policy.allow(scope, nil, %{host: "10.0.0.12"})

      assert {:ok, uncovered} = Policy.uncovered(scope, since())

      assert uncovered |> Enum.map(& &1.host) |> Enum.sort() ==
               Enum.sort(~w(10.0.0.012 167772172 0xa.0.0.12 ::ffff:10.0.0.12 [::ffff:10.0.0.12]))
    end

    test "a destination no rule can change says so: the wall refused it, or no rule can name its host" do
      %{scope: scope} = sign_up_fixture()

      started_run(scope, @site,
        egress: [
          allowed("Files.CDN.example."),
          denied("Files.CDN.example.", %{"rule" => "wall:host-form"}),
          allowed("metadata.internal"),
          denied("metadata.internal", %{"rule" => "wall:own-address"}),
          denied("docs.example", %{"path" => "/a/%2e%2e/b", "path_rule" => "wall:ambiguous-path"}),
          allowed("10.0.0.012"),
          denied("10.0.0.012", %{"path" => "/x"}),
          allowed("flags.example"),
          denied("flags.example", %{"path" => "/x"})
        ]
      )

      unchangeable = ~w(Files.CDN.example. metadata.internal docs.example 10.0.0.012)

      assert {:ok, uncovered} = Policy.uncovered(scope, since())
      assert {:ok, denied} = Policy.denied_destinations(scope, since())
      assert length(uncovered) == 4 and length(denied) == 5

      for destination <- uncovered ++ denied do
        assert destination.unchangeable == destination.host in unchangeable, destination.host
      end

      # A locked deny that covers one the wall refused: the wall decided, so no rule is
      # said to hold it, where the rule is named for one a rule can change.
      {:ok, _} = Policy.deny(scope, nil, %{host: "metadata.internal", locked: true})
      {:ok, _} = Policy.deny(scope, nil, %{host: "flags.example", locked: true})
      assert {:ok, denied} = Policy.denied_destinations(scope, since())

      assert %{locked: nil, above: nil, unchangeable: true} =
               Enum.find(denied, &(&1.host == "metadata.internal"))

      assert %{locked: "flags.example", unchangeable: false} =
               Enum.find(denied, &(&1.host == "flags.example"))
    end

    test "a destination without a tool names none" do
      %{scope: scope} = sign_up_fixture()
      started_run(scope, @site, egress: [allowed("api.example")])

      assert {:ok, [%{host: "api.example", tool: nil}]} = Policy.uncovered(scope, since())
    end
  end

  describe "uncovered and a target's own mode" do
    test "the workspace's form leaves out a target that does not follow the workspace", ctx do
      {:ok, _} = Policy.set_mode(ctx.scope, ctx.docs, "observe")

      assert {:ok, [new, push]} = Policy.uncovered(ctx.scope, since())
      # acme/docs reached new.example and mcp.example;
      # enforcing the workspace changes neither.
      assert %{host: "new.example", attempts: 2, runs: 2} = new
      assert Enum.map(new.targets, & &1.path) == ["acme/site"]
      assert push.host == "git.example"

      assert {:ok, same} = Policy.uncovered(ctx.scope, nil, since())
      assert same == [new, push]

      {:ok, _} = Policy.set_mode(ctx.scope, ctx.docs, :inherit)
      assert {:ok, [_, _, %{host: "mcp.example"}]} = Policy.uncovered(ctx.scope, since())
    end

    test "a target's form is its own runs under its own rules, whatever its mode", ctx do
      for mode <- ["observe", "enforce", :inherit] do
        {:ok, _} = Policy.set_mode(ctx.scope, ctx.docs, mode)

        assert {:ok, [%{host: "mcp.example", attempts: 1}, %{host: "new.example", attempts: 1}]} =
                 Policy.uncovered(ctx.scope, ctx.docs, since())
      end

      # mcp.example is allowed in acme/site by its own rule.
      assert {:ok,
              [
                %{host: "git.example", path: "/acme/site.git/git-receive-pack"},
                %{host: "new.example"}
              ]} =
               Policy.uncovered(ctx.scope, ctx.target, since())
    end

    @tag needs: [:security, :factory]
    test "a run of the queue counts in the target it runs in, whatever its labels say", ctx do
      # A stage run after Explore runs in one of its work item's targets: acme/docs here.
      run = run_fixture(ctx.scope)
      queue_run!(ctx.scope, run, queued: [target_id: ctx.docs.id])
      run = Repo.get!(Apiary.Runs.Run, run.id)
      time = DateTime.add(DateTime.utc_now(), -60, :second)

      event_fixture(run, 2, "run.started", started_data(%{"labels" => @site}), time: time)
      event_fixture(run, 4, "run.egress", egress_data(allowed("docs-only.example")), time: time)

      {:ok, _run} = Apiary.Runs.Projector.project(run)

      assert {:ok, uncovered} = Policy.uncovered(ctx.scope, ctx.docs, since())
      assert %{runs: 1} = Enum.find(uncovered, &(&1.host == "docs-only.example"))

      assert {:ok, uncovered} = Policy.uncovered(ctx.scope, ctx.target, since())
      refute Enum.any?(uncovered, &(&1.host == "docs-only.example"))
    end

    test "another workspace's target has nothing", ctx do
      %{scope: other} = sign_up_fixture()
      assert {:ok, []} = Policy.uncovered(other, ctx.target, since())
    end
  end

  test "the cap is the configuration's at each call, so a page can be shown a workspace over it",
       ctx do
    assert Activity.cap() == 20_000
    previous = Application.get_env(:apiary, Activity)
    Application.put_env(:apiary, Activity, cap: 3)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:apiary, Activity, previous),
        else: Application.delete_env(:apiary, Activity)
    end)

    assert Activity.cap() == 3
    assert :unavailable = Policy.uncovered(ctx.scope, since())
    assert :unavailable = Policy.denied_summary(ctx.scope, since())
    assert :unavailable = Policy.rule_activity(ctx.scope, nil, since())
  end

  test "denied_summary/2: the attempts denied and their hosts", ctx do
    assert {:ok, %{denied: 4, hosts: 3}} = Policy.denied_summary(ctx.scope, since())
  end

  test "denied_summary/2 and the overview count hosts as Network access does", ctx do
    run_api = %{"host" => "run-api.qory.invalid", "port" => 80, "rule" => "wall:run-api"}

    started_run(ctx.scope, @site,
      egress: [
        denied("ads.example", %{"path" => "/a"}),
        denied("ads.example", %{"port" => 8443}),
        denied("run-api.qory.invalid", Map.put(run_api, "path", "/v1/a")),
        denied("run-api.qory.invalid", Map.put(run_api, "path", "/v1/b"))
      ]
    )

    # ads.example, mcp.example, other.example and the run API.
    assert {:ok, %{denied: 8, hosts: 4}} = Policy.denied_summary(ctx.scope, since())

    assert {:ok, %{denied_hosts: 4}} =
             Policy.overview_activity(ctx.scope, since(), since())
  end

  describe "rule_activity/3" do
    test "counts each connection on the rule the gateway would report", ctx do
      assert {:ok, counts} = Policy.rule_activity(ctx.scope, nil, since())

      assert counts[ctx.api.id] == %{allowed: 2, denied: 0}
      assert counts[ctx.cdn.id] == %{allowed: 1, denied: 0}
      assert counts[ctx.git.id] == %{allowed: 2, denied: 0}
      assert counts[ctx.ads.id] == %{allowed: 0, denied: 2}
      # The target's rule decided its run's connection; the other target's had none.
      assert counts[ctx.mcp.id] == %{allowed: 0, denied: 1}
      assert map_size(counts) == 5
    end

    test "a target's page reads its own runs, and names the workspace's rules that decided",
         ctx do
      assert {:ok, counts} = Policy.rule_activity(ctx.scope, ctx.docs, since())
      assert counts == %{}

      assert {:ok, counts} = Policy.rule_activity(ctx.scope, ctx.target, since())
      assert counts[ctx.api.id] == %{allowed: 2, denied: 0}
      assert counts[ctx.mcp.id] == %{allowed: 0, denied: 1}
    end

    test "a host a deny covers is counted on the deny, decided before the suffix that allows it",
         ctx do
      {:ok, deny} = Policy.deny(ctx.scope, nil, %{host: "x.cdn.example"})
      assert {:ok, counts} = Policy.rule_activity(ctx.scope, nil, since())
      # The record, from before the deny, says it was let through; it is counted on the deny.
      assert counts[deny.id] == %{allowed: 1, denied: 0}
      refute Map.has_key?(counts, ctx.cdn.id)

      # Denied in either mode already: enforcing would not start denying it.
      assert {:ok, uncovered} = Policy.uncovered(ctx.scope, since())
      refute Enum.any?(uncovered, &(&1.host == "x.cdn.example"))
      assert Enum.any?(uncovered, &(&1.host == "new.example"))
    end

    test "an exact name is reported before the suffix that also matches", ctx do
      {:ok, exact} = Policy.allow(ctx.scope, nil, %{host: "x.cdn.example"})
      assert {:ok, counts} = Policy.rule_activity(ctx.scope, nil, since())
      assert counts[exact.id] == %{allowed: 1, denied: 0}
      refute Map.has_key?(counts, ctx.cdn.id)
    end
  end

  test "isolation: another workspace reads nothing of this one, and its target is not a holder",
       ctx do
    %{scope: other} = sign_up_fixture()

    assert {:ok, []} = Policy.uncovered(other, since())
    assert {:ok, %{denied: 0, hosts: 0}} = Policy.denied_summary(other, since())
    assert {:ok, %{}} = Policy.rule_activity(other, nil, since())
    assert {:ok, counts} = Policy.rule_activity(other, ctx.target, since())
    assert counts == %{}

    # A rule of the same host in the other workspace
    # is not counted from this workspace's record.
    {:ok, _rule} = Policy.allow(other, nil, %{host: "api.example"})
    assert {:ok, counts} = Policy.rule_activity(other, nil, since())
    assert counts == %{}
  end
end

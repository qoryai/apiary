defmodule Apiary.Runs.RecordTest do
  use Apiary.DataCase, async: true

  import Apiary.AccessKeysFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Ecto.Query, only: [from: 2]

  alias Apiary.Runs.{Projector, Record, Run}
  alias Apiary.Runs.Record.Timeline
  alias Mix.Tasks.Apiary.Demo

  defp demo(scope, name, now \\ DateTime.utc_now()) do
    %{access_key: access_key} = access_key_fixture(scope)
    file = Enum.find(Demo.files(), &(&1 |> Path.dirname() |> Path.basename() == name))
    {:ok, run} = Demo.replay(access_key, file, now)
    run
  end

  defp projected(scope, events \\ record()) do
    run = run_fixture(scope)
    events_fixture(run, events)
    {:ok, run} = Projector.project(run)
    run
  end

  setup do
    %{scope: scope_fixture()}
  end

  describe "fetch_run/2" do
    test "finds a run of the workspace by its `rn_` id", %{scope: scope} do
      run = run_fixture(scope)
      assert {:ok, %Run{id: id}} = Record.fetch_run(scope, run.public_id)
      assert id == run.id
    end

    test "a run of another workspace, an unknown id, the node's run id and a malformed id are not found",
         %{scope: scope} do
      other = run_fixture(scope_fixture())
      run = run_fixture(scope)

      assert Record.fetch_run(scope, other.public_id) == :error
      assert Record.fetch_run(scope, Run.new_public_id()) == :error
      assert Record.fetch_run(scope, run.node_run_id) == :error
      assert Record.fetch_run(scope, String.slice(run.public_id, 0, 11)) == :error
      assert Record.fetch_run(scope, "0191f2a4") == :error
      assert Record.fetch_run(scope, <<0::128>>) == :error
      assert Record.fetch_run(scope, nil) == :error
    end
  end

  describe "with a run of another workspace handed in" do
    test "every read is empty", %{scope: scope} do
      theirs = scope_fixture()
      run = projected(theirs)

      assert Record.timeline(scope, run).items == []
      assert %{rows: [], total: 0} = Record.connections(scope, run)
      assert %{all: 0, attempts: 0} = Record.connection_counts(scope, run)
      assert Record.background(scope, run) == []
      assert Record.session_id(scope, run) == nil
      assert Record.policy(scope, run) == nil
      assert %{chunks: 0, bytes: 0, through: 0, streams: []} = Record.log_summary(scope, run)
      assert Record.log_through(scope, run, 0) == {0, true}
      assert Record.reload(scope, run) == nil

      refute Record.timeline(theirs, run).items == []
    end
  end

  describe "timeline/2 and items/5 on the demo session" do
    setup %{scope: scope} do
      %{run: demo(scope, "session-with-subagents")}
    end

    test "three lanes, bracketed by the subagents' start and finish", %{scope: scope, run: run} do
      index = Record.timeline(scope, run)

      assert [
               %{id: "main", rail: 0},
               %{
                 id: "agent-demo-a1",
                 type: "Explore",
                 rail: 1,
                 color: :a,
                 started_seq: 22,
                 finished_seq: 37
               },
               %{
                 id: "agent-demo-a2",
                 type: "general-purpose",
                 rail: 2,
                 color: :b,
                 started_seq: 23,
                 finished_seq: 50
               }
             ] = Enum.map(~w(main agent-demo-a1 agent-demo-a2), &Timeline.lane(index, &1))

      assert index.rails == 3
      assert index.background == %{tasks: [], count: 0}
      assert index.through == 103
      assert index.hook_events > 0
    end

    test "a denied connection sits inside the one call that was open", %{scope: scope, run: run} do
      index = Record.timeline(scope, run)
      assert index.by_seq[60] == 59
      assert index.by_seq[86] == 85

      [npm] = Record.items(scope, run, Enum.filter(index.items, &(&1.seq == 59)))

      assert %{
               kind: :tool,
               tool: "Bash",
               status: :failed,
               denied_inside: true,
               summary: nil,
               connections: [
                 %{host: "registry.example", decision: "denied", outcome: "refused", rule: nil}
               ]
             } = npm

      # While the two Task calls were open, a connection stands between items.
      assert %{kind: kind, open_calls: 2} = Enum.find(index.items, &(24 in &1.seqs))
      assert kind in [:connection, :connection_group]
    end

    test "every item builds, in sequence order, and none is a heartbeat or a log chunk", %{
      scope: scope,
      run: run
    } do
      index = Record.timeline(scope, run)
      items = Record.items(scope, run, index.items)

      assert length(items) == length(index.items)
      assert Enum.map(items, & &1.sequence) == Enum.sort(Enum.map(items, & &1.sequence))
      # The run's start shows the runtime of the session's start, sequence 3.
      assert %{kind: :run_started, runtime: "claude", runtime_version: "2.1.273"} = hd(items)
      assert %{seq: 2, session_seq: 3} = hd(index.items)
      assert %{kind: :run_exited, exit_code: 0} = List.last(items)

      assert %{kind: :result, cost_usd: 0.8412, turns: 14} =
               Enum.find(items, &(&1.kind == :result))
    end
  end

  describe "connections/2" do
    test "denied destinations first, each with the fields of its last attempt", %{scope: scope} do
      run = demo(scope, "session-with-subagents")

      assert %{rows: connections, total: total, page: 1, pages: 1} =
               Record.connections(scope, run)

      assert total == length(connections)

      # The counts are the hosts' (`hosts/3`): a host's paths are one.
      hosts = connections |> Enum.map(& &1.host) |> Enum.uniq() |> length()
      assert %{all: ^hosts, attempts: attempts} = Record.connection_counts(scope, run)
      assert attempts == connections |> Enum.map(& &1.attempts) |> Enum.sum()

      assert %{rows: denied, total: 2} = Record.connections(scope, run, decision: "denied")
      assert Enum.all?(denied, &(&1.denied > 0))

      assert [%{denied: d1}, %{denied: d2} | rest] = connections
      assert d1 > 0 and d2 > 0
      assert Enum.all?(rest, &(&1.denied == 0))

      git = Enum.find(connections, &(&1.path == "/acme/shop.git/git-upload-pack"))

      assert %{
               host: "codeberg.org",
               method: "HTTPS",
               request_method: "POST",
               decision: "allowed",
               rule: "codeberg.org",
               path_rule: "/acme/shop.git/*",
               credential: "forge-token",
               mode: "enforce",
               outcome: "connected"
             } = git

      assert %{outcome: "dial_failed", decision: "allowed"} =
               Enum.find(connections, &(&1.host == "cdn.packages.example.com"))
    end
  end

  describe "hosts/3" do
    test "a host the session and a harness fetch reached is one row, made from the session's",
         %{scope: scope} do
      git = fn extra ->
        Map.merge(egress_data(%{"host" => "git.example", "rule" => "git.example"}), extra)
      end

      run =
        projected(scope, [
          {1, "run.egress", git.(%{"path" => "/a"})},
          {2, "run.egress", git.(%{"channel" => "stack", "path" => "/b"})},
          {3, "run.egress", egress_data(%{"host" => "only.example", "channel" => "stack"})}
        ])

      assert %{rows: [only, git_row], total: 2} = Record.hosts(scope, run)
      assert %{host: "git.example", channel: "session", path: "/a", attempts: 2} = git_row
      assert %{host: "only.example", channel: "stack"} = only
      assert %{all: 2, attempts: 3} = Record.connection_counts(scope, run)
      assert Record.host_paths(scope, run, "git.example") == [{"/a", 1}, {"/b", 1}]
    end

    test "a host's patterns are made from its 500 paths with the most attempts", %{scope: scope} do
      run = projected(scope, [{1, "run.started", started_data()}])
      now = DateTime.utc_now()

      row = fn path, attempts ->
        %{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: run.id,
          channel: "session",
          host: "busy.example",
          port: 443,
          path: path,
          attempts: attempts,
          allowed: attempts,
          last_decision: "allowed",
          first_seen_at: now,
          last_seen_at: now
        }
      end

      rows = [row.("/top", 9) | for(n <- 1..499, do: row.("/files/f#{n}x", 2))]
      Apiary.Repo.insert_all(Apiary.Runs.Connection, [row.("/zzz", 1) | rows])

      paths = Record.host_paths(scope, run, "busy.example")
      assert length(paths) == 500
      assert hd(paths) == {"/top", 9}
      refute {"/zzz", 1} in paths
    end

    test "one row per host, its counts summed and its last attempt's reason; the run API's last",
         %{scope: scope} do
      api = fn path ->
        egress_data(%{
          "host" => "run-api.qory.invalid",
          "port" => 80,
          "method" => "HTTP",
          "path" => path,
          "rule" => "wall:run-api"
        })
      end

      run =
        projected(scope, [
          {1, "run.egress", api.("/v1/runs/rn_6fvqdn2y/work-item")},
          {2, "run.egress",
           egress_data(%{
             "host" => "forge.example",
             "path" => "/repos/acme/shop/pulls/pr_41",
             "decision" => "denied",
             "outcome" => "refused",
             "rule" => ""
           })},
          {3, "run.egress",
           egress_data(%{
             "host" => "forge.example",
             "port" => 8443,
             "path" => "/repos/acme/shop/pulls/pr_38",
             "decision" => "denied",
             "outcome" => "refused",
             "rule" => ""
           })},
          {4, "run.egress",
           egress_data(%{
             "host" => "forge.example",
             "path" => "/repos/acme/shop/issues/is_41/comments",
             "rule" => "forge.example"
           })},
          {5, "run.egress", api.("/v1/runs/rn_6fvqdn2y/artifacts/av_k2p8w5r1zt6n")},
          {6, "run.egress",
           Map.merge(api.("/v1/runs/rn_6fvqdn2y/artifacts/av_7hq2m4x9kd3c"), %{
             "decision" => "denied",
             "outcome" => "refused"
           })},
          {7, "run.egress", egress_data(%{"host" => "registry.example", "path" => ""})},
          {8, "run.egress",
           egress_data(%{
             "host" => "forge.example",
             "path" => "/repos/acme/shop/pulls/pr_41",
             "decision" => "denied",
             "outcome" => "refused",
             "rule" => ""
           })}
        ])

      assert %{rows: rows, total: 3, page: 1, pages: 1} = Record.hosts(scope, run)

      # Denied first, the run API's requests last, as one host, though denied too.
      assert [forge, registry, run_api] = rows
      assert %{host: "forge.example", attempts: 4, allowed: 1, denied: 3, paths: true} = forge
      assert %{run_api: false} = forge
      # The reason is the last attempt's, and so is the connection the rule is made from.
      assert %{decision: "denied", path: "/repos/acme/shop/pulls/pr_41", port: 443} = forge

      assert {:ok, %{path: "/repos/acme/shop/pulls/pr_41"}} =
               Record.connection(scope, run, forge.id)

      assert %{host: "registry.example", attempts: 1, paths: false, run_api: false} = registry

      assert %{host: "run-api.qory.invalid", attempts: 3, denied: 1, run_api: true} = run_api

      # The counts count hosts, as the list's views do.
      assert %{all: 3, denied: 2, allowed: 3, attempts: 8} = Record.connection_counts(scope, run)

      assert %{rows: [%{host: "forge.example"}, %{run_api: true}], total: 2} =
               Record.hosts(scope, run, decision: "denied")

      assert Record.host_paths(scope, run, "forge.example") == [
               {"/repos/acme/shop/pulls/{pull}", 3},
               {"/repos/acme/shop/issues/{issue}/comments", 1}
             ]

      assert Record.host_paths(scope, run, "run-api.qory.invalid") == [
               {"/v1/runs/{run}/artifacts/{artifact}", 2},
               {"/v1/runs/{run}/work-item", 1}
             ]

      assert Record.host_paths(scope, run, "registry.example") == []
    end
  end

  describe "tool invocations" do
    test "a connection names the tool whose host its last attempt was for and what answered", %{
      scope: scope
    } do
      run = projected(scope, tool_record())

      assert %{rows: rows, total: 3} = Record.connections(scope, run)

      # Denied first: the request a path rule refused never reached the tool, and names
      # the tool whose host it was for.
      assert [
               %{
                 host: "files.tools.internal",
                 path: "/media/acme/other/checkout.png",
                 decision: "denied",
                 tool: "files",
                 status: nil
               }
               | _
             ] = rows

      assert %{tool: "files", status: 201, attempts: 2, request_method: "PUT"} =
               Enum.find(rows, &(&1.path == "/media/acme/shop/checkout.png"))

      assert %{tool: nil, status: nil} = Enum.find(rows, &(&1.host == "api.example.com"))
    end

    test "the policy in force lists the run's tools and the hosts they serve", %{scope: scope} do
      run = projected(scope, tool_record())

      assert %{
               tools: [%{"name" => "files", "hosts" => ["files.tools.internal"]}],
               terminated: ["files.tools.internal"],
               credentials: []
             } = Record.policy(scope, run)

      # Bounded like the credentials: twenty tools of ten hosts, names and hosts cut.
      many =
        for n <- 1..30,
            do: %{
              "name" => "t#{n}" <> String.duplicate("x", 200),
              "hosts" => for(m <- 1..20, do: "h#{m}.tools.internal")
            }

      run =
        projected(scope, [
          {1, "run.started", started_data()},
          {2, "run.policy_applied", tool_policy_data(%{"tools" => [7, %{"name" => 1} | many]})}
        ])

      assert %{tools: tools} = Record.policy(scope, run)
      assert length(tools) == 20
      assert %{"name" => name, "hosts" => hosts} = hd(tools)
      assert String.starts_with?(name, "t1x") and String.length(name) == 120
      assert length(hosts) == 10

      run = projected(scope)
      assert %{tools: []} = Record.policy(scope, run)
    end

    test "the policy in force reads each credential's and each tool's argument", %{
      scope: scope
    } do
      # An e with an acute accent as one code point, U+00E9 (two bytes), and as "e" and the
      # combining accent U+0301: two code points and one grapheme. The database counts code
      # points, and so does the cut.
      e = "\u00E9"
      combining = "e\u0301"

      credentials =
        [
          %{
            "name" => "forge-token",
            "argument" => "acme/shop",
            "hosts" => ["forge.example"],
            "scheme" => "basic"
          },
          %{
            "name" => "forge-token",
            "argument" => "acme/shop",
            "hosts" => ["api.forge.example"],
            "scheme" => "bearer"
          },
          %{"name" => "model", "hosts" => ["api.model.example"], "scheme" => "header"},
          %{"name" => "whole", "argument" => String.duplicate("w", 4096), "hosts" => []},
          %{"name" => "long", "argument" => String.duplicate("l", 5000), "hosts" => []},
          %{"name" => "accent", "argument" => String.duplicate(e, 5000), "hosts" => []},
          %{
            "name" => "combining",
            "argument" => String.duplicate(combining, 3000),
            "hosts" => []
          },
          %{"name" => "empty", "argument" => "", "hosts" => []},
          %{"name" => "number", "argument" => 7, "hosts" => []}
        ]

      data =
        tool_policy_data(%{
          "credentials" => credentials,
          "tools" => [
            %{
              "name" => "files",
              "argument" => "acme/shop",
              "hosts" => ["files.tools.internal"]
            },
            %{"name" => "bare", "hosts" => []}
          ]
        })

      run =
        projected(scope, [{1, "run.started", started_data()}, {2, "run.policy_applied", data}])

      assert %{credentials: read, tools: tools} = policy = Record.policy(scope, run)

      # One entry per use, as the event lists them; the argument whole up to the contract's
      # 4096 code points, cut there visibly, and nil when the entry has no non-empty string.
      assert read ==
               [
                 %{
                   "name" => "forge-token",
                   "argument" => "acme/shop",
                   "hosts" => ["forge.example"]
                 },
                 %{
                   "name" => "forge-token",
                   "argument" => "acme/shop",
                   "hosts" => ["api.forge.example"]
                 },
                 %{"name" => "model", "argument" => nil, "hosts" => ["api.model.example"]},
                 %{"name" => "whole", "argument" => String.duplicate("w", 4096), "hosts" => []},
                 %{
                   "name" => "long",
                   "argument" => String.duplicate("l", 4096) <> "…",
                   "hosts" => []
                 },
                 %{
                   "name" => "accent",
                   "argument" => String.duplicate(e, 4096) <> "…",
                   "hosts" => []
                 },
                 %{
                   "name" => "combining",
                   "argument" => String.duplicate(combining, 2048) <> "…",
                   "hosts" => []
                 },
                 %{"name" => "empty", "argument" => nil, "hosts" => []},
                 %{"name" => "number", "argument" => nil, "hosts" => []}
               ]
               # A credential without a purpose is a work credential; a tool has none.
               |> Enum.map(&Map.put(&1, "purpose", "work"))

      assert tools == [
               %{
                 "name" => "files",
                 "argument" => "acme/shop",
                 "hosts" => ["files.tools.internal"]
               },
               %{"name" => "bare", "argument" => nil, "hosts" => []}
             ]

      # Counted as the page groups them: the two uses of forge-token are one; empty and
      # number have no argument, each an entry of its own name.
      assert policy.credentials_count == 8
      assert policy.tools_count == 2
    end

    test "a harness credential listed by its name and purpose alone is read with no hosts",
         %{scope: scope} do
      data =
        tool_policy_data(%{
          "credentials" => [
            %{"name" => "work-1", "purpose" => "work", "hosts" => ["git.example"]},
            %{"name" => "harness-1", "purpose" => "harness"},
            %{"name" => "odd", "purpose" => 7, "hosts" => ["odd.example"]}
          ]
        })

      run =
        projected(scope, [{1, "run.started", started_data()}, {2, "run.policy_applied", data}])

      assert %{credentials: read, credentials_count: 3} = Record.policy(scope, run)

      assert read == [
               %{
                 "name" => "work-1",
                 "argument" => nil,
                 "hosts" => ["git.example"],
                 "purpose" => "work"
               },
               %{"name" => "harness-1", "argument" => nil, "hosts" => [], "purpose" => "harness"},
               %{
                 "name" => "odd",
                 "argument" => nil,
                 "hosts" => ["odd.example"],
                 "purpose" => "work"
               }
             ]
    end

    test "the counts of credentials and tools cover the entries past the twentieth", %{
      scope: scope
    } do
      # Fifteen credentials of two uses each: the first twenty uses are ten credentials.
      uses =
        for n <- 1..15, host <- ["a", "b"] do
          %{"name" => "c#{n}", "argument" => "acme/r#{n}", "hosts" => ["#{host}#{n}.example"]}
        end

      run =
        projected(scope, [
          {1, "run.started", started_data()},
          {2, "run.policy_applied",
           tool_policy_data(%{
             "credentials" => uses ++ ["junk", %{"hosts" => []}],
             "tools" => for(n <- 1..25, do: %{"name" => "t#{n}", "hosts" => []})
           })}
        ])

      policy = Record.policy(scope, run)
      assert length(policy.credentials) == 20
      assert policy.credentials_count == 15
      assert length(policy.tools) == 20
      assert policy.tools_count == 25
    end

    test "the timeline reads tool invocations as calls, and groups a tool's allowed calls", %{
      scope: scope
    } do
      run = projected(scope, tool_record())
      index = Record.timeline(scope, run)
      items = Record.items(scope, run, index.items)

      assert Enum.map(items, & &1.kind) ==
               [:run_started, :policy_applied, :connection, :connection_group, :connection] ++
                 [:run_exited]

      assert %{tools: [%{name: "files", hosts: ["files.tools.internal"]}]} =
               Enum.find(items, &(&1.kind == :policy_applied))

      assert %{connection: %{tool: nil, host: "api.example.com"}} = Enum.at(items, 2)

      assert %{
               tool: "files",
               host: "files.tools.internal",
               connections_count: 2,
               connections: [
                 %{tool: "files", status: 200, request_id: "8d0c3f6a1b2e4d5f9a7c6b5e4d3c2b1a"},
                 %{tool: "files", status: 201, request_id: "0a1b2c3d4e5f60718293a4b5c6d7e8f9"}
               ]
             } = Enum.at(items, 3)

      assert %{
               connection: %{
                 tool: "files",
                 decision: "denied",
                 status: nil,
                 request_id: "1f2e3d4c5b6a79880a9b8c7d6e5f4a3b"
               }
             } = Enum.at(items, 4)
    end

    test "allowed calls of one tool do not group with a plain connection to the host", %{
      scope: scope
    } do
      # Not what Forager sends (a tool's host always goes to the tool), but a group must
      # never hide whose calls it holds.
      run =
        projected(scope, [
          {1, "run.egress", tool_invocation_data()},
          {2, "run.egress", tool_invocation_data() |> Map.delete("tool")},
          {3, "run.egress", tool_invocation_data(%{"tool" => "other"})}
        ])

      assert [%{kind: :connection}, %{kind: :connection}, %{kind: :connection}] =
               Record.timeline(scope, run).items
    end

    test "the query cuts what Timeline.slim/2 cuts, on a run with tools", %{scope: scope} do
      run =
        projected(scope, [
          {9, "run.policy_applied",
           tool_policy_data(%{
             "tools" => [
               %{"name" => String.duplicate("n", 200), "hosts" => ["a", 7, "b"]},
               %{"name" => "bare"},
               %{"name" => "short", "argument" => "acme/shop", "hosts" => ["s"]},
               %{"name" => "long", "argument" => String.duplicate("l", 4096), "hosts" => []},
               %{"name" => "accent", "argument" => String.duplicate("\u00E9", 300)},
               %{"name" => "combining", "argument" => String.duplicate("e\u0301", 200)},
               %{"name" => "number", "argument" => 7},
               "junk"
             ]
           })},
          {10, "run.egress", tool_invocation_data(%{"status" => "200", "request_id" => 5})}
          | tool_record()
        ])

      index = Record.timeline(scope, run)

      whole =
        Repo.all(
          from e in Apiary.Runs.Event,
            where: e.run_id == ^run.id,
            select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
        )
        |> Map.new(&{&1.sequence, Timeline.slim(&1)})

      items = Record.items(scope, run, index.items)
      assert items == Timeline.build(index.items, whole)

      # The timeline cuts an argument at 256 code points, "…" after; the run's Details does not.
      arguments =
        for %{kind: :policy_applied, seq: 9, tools: tools} <- items,
            tool <- tools,
            into: %{},
            do: {tool.name, tool.argument}

      assert arguments["short"] == "acme/shop"
      assert arguments["long"] == String.duplicate("l", 256) <> "…"
      assert arguments["accent"] == String.duplicate("\u00E9", 256) <> "…"
      assert arguments["combining"] == String.duplicate("e\u0301", 128) <> "…"
      assert arguments["number"] == nil and arguments["bare"] == nil

      # Its summary line shows 64 code points of it, "…" after.
      shown =
        for %{kind: :policy_applied, seq: 9, tools: tools} <- items,
            tool <- tools,
            into: %{},
            do: {tool.name, tool.argument_shown}

      assert shown["short"] == "acme/shop"
      assert shown["long"] == String.duplicate("l", 64) <> "…"
      assert shown["accent"] == String.duplicate("\u00E9", 64) <> "…"
      assert shown["combining"] == String.duplicate("e\u0301", 32) <> "…"
      assert shown["number"] == nil and shown["bare"] == nil
    end
  end

  describe "the log" do
    test "summary, through and pages", %{scope: scope} do
      run = projected(scope)

      assert %{chunks: 2, bytes: 12, through: 10, streams: ["stderr", "stdout"]} =
               Record.log_summary(scope, run)

      assert Record.log_through(scope, run, 0) == {10, true}
      assert Record.log_through(scope, run, 0, limit: 1) == {6, false}
      assert Record.log_through(scope, run, 6) == {10, true}
      assert Record.log_through(scope, run, 10) == {10, true}
      assert Record.log_through(scope, run, 0, stream: "stdout") == {6, true}
      assert Record.log_through(scope, run, 0, limit: :all) == {10, true}
      # Short of a sequence: the chunks below it, and whether they were all of them.
      assert Record.log_through(scope, run, 0, before: 10) == {6, true}
      assert Record.log_through(scope, run, 0, before: 6) == {0, true}
      assert Record.log_through(scope, run, 0, before: 10, limit: 1) == {6, false}

      collect = fn bytes, acc -> {:cont, [acc, bytes]} end

      assert scope |> Record.log_pages(run, 0, 10, [], collect) |> IO.iodata_to_binary() ==
               "building\n" <> <<255, 0, 10>>

      assert scope |> Record.log_pages(run, 6, 10, [], collect) |> IO.iodata_to_binary() ==
               <<255, 0, 10>>

      assert scope |> Record.log_pages(run, 0, 6, [], collect) |> IO.iodata_to_binary() ==
               "building\n"

      assert scope
             |> Record.log_pages(run, 0, 10, [], collect, stream: "stderr")
             |> IO.iodata_to_binary() ==
               <<255, 0, 10>>
    end

    test "a long log comes in pages and a reader can stop", %{scope: scope} do
      run = run_fixture(scope)

      events =
        for n <- 1..450,
            do: {n, "run.log", %{"stream" => "terminal", "bytes" => Base.encode64("#{n}\n")}}

      events_fixture(run, events)
      {:ok, run} = Projector.project(run)

      pages =
        Record.log_pages(scope, run, 0, 450, [], fn bytes, acc ->
          {:cont, [length(bytes) | acc]}
        end)

      assert Enum.reverse(pages) == [200, 200, 50]

      assert Record.log_pages(scope, run, 0, 450, 0, fn _bytes, acc -> {:halt, acc + 1} end) == 1
    end
  end

  describe "policy/2 and session_id/2" do
    test "the last policy applied and the session", %{scope: scope} do
      run = projected(scope)

      assert %{
               sequence: 12,
               source: "fetched",
               mode: "enforce",
               allow: ["api.example.com"],
               allow_count: 1,
               terminated: [],
               credentials: []
             } = Record.policy(scope, run)

      assert Record.session_id(scope, run) == "session-1"
      assert Record.policy(scope, run_fixture(scope)) == nil
    end
  end

  describe "a session's runtime texts, results and denials" do
    test "the index has the texts and thinking; the rows are the slim events", %{scope: scope} do
      run = projected(scope, runtime_record())
      index = Record.timeline(scope, run)

      assert index.texts == 2

      kinds = for item <- index.items, item.kind in [:text, :thinking, :tool], do: item.kind
      assert kinds == [:text, :tool, :tool, :thinking, :text]

      whole =
        Repo.all(
          from e in Apiary.Runs.Event,
            where: e.run_id == ^run.id,
            select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
        )
        |> Map.new(&{&1.sequence, Timeline.slim(&1)})

      # jsonb_pretty and Jason indent differently: the wells of JSON are compared parsed.
      parsed = fn items ->
        for item <- items do
          Map.update(item, :wells, [], fn wells ->
            for well <- wells do
              if well.format == :json,
                do: %{well | text: Jason.decode!(well.text), bytes: nil},
                else: well
            end
          end)
        end
      end

      rows = Record.items(scope, run, index.items)
      assert parsed.(rows) == parsed.(Timeline.build(index.items, whole))

      assert %{summary: "harness:greet", result: %{text: "Launching skill: harness:greet"}} =
               Enum.find(rows, &(&1[:tool] == "Skill"))

      assert %{status: :denied, reason: "Quoted text in this command can't be checked" <> _} =
               Enum.find(rows, &(&1[:tool] == "Bash"))

      assert %{cost_usd: 0.0912, outcome: "success"} = Enum.find(rows, &(&1.kind == :result))
    end

    test "a call's light item has the type of its end, as its row has", %{scope: scope} do
      run = projected(scope, runtime_record())
      index = Record.timeline(scope, run)

      assert for(item <- index.items, item.kind == :tool, do: item.end_type) ==
               [:finished, :denied]

      rows = Record.items(scope, run, index.items)

      assert for(row <- rows, row.kind == :tool, do: {row.tool, row.status}) ==
               [{"Skill", :finished}, {"Bash", :denied}]
    end

    test "a call's input leaves out a content that is a cut copy of its message, as slim/2 does",
         %{scope: scope} do
      message = "Your report at /workspace/.reports/explorer-1.md failed the report check."
      preview = String.slice(message, 0, 49) <> "…"

      call = fn sequence, id, input ->
        {sequence, "runtime.tool_started",
         %{
           "session_id" => "session-1",
           "session" => 1,
           "tool" => "SendMessage",
           "tool_use_id" => id,
           "input" => input
         }}
      end

      # Each input, and whether its content is left out.
      cases = [
        {%{"to" => "agent-1", "content" => preview, "message" => message}, :removed},
        {%{"to" => "agent-1", "content" => "Other text…", "message" => message}, :kept},
        {%{"content" => "é…", "message" => "éa"}, :removed},
        {%{"content" => "…", "message" => ""}, :removed},
        # The message is shorter than the content's text before the "…".
        {%{"content" => "abc…", "message" => "ab"}, :kept},
        {%{"content" => "é…", "message" => "ea"}, :kept},
        {%{"content" => 42, "message" => "x"}, :kept}
      ]

      calls =
        for {{input, _}, n} <- Enum.with_index(cases, 4), do: call.(n, "toolu_#{n}", input)

      run =
        projected(
          scope,
          [
            {1, "run.started", started_data()},
            {2, "session.started", session_started_data()},
            {3, "runtime.started", %{"session_id" => "session-1", "session" => 1}}
          ] ++ calls
        )

      index = Record.timeline(scope, run)
      rows = Record.items(scope, run, index.items)

      inputs =
        for %{kind: :tool, wells: [%{label: "input", text: text}]} <- rows,
            do: Jason.decode!(text)

      assert length(inputs) == length(cases)

      for {shown, {input, result}} <- Enum.zip(inputs, cases) do
        case result do
          :removed -> assert shown == Map.delete(input, "content")
          :kept -> assert shown == input
        end
      end

      whole =
        Repo.all(
          from e in Apiary.Runs.Event,
            where: e.run_id == ^run.id,
            select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
        )
        |> Map.new(&{&1.sequence, Timeline.slim(&1)})

      # jsonb_pretty and Jason indent differently: the wells of JSON are compared parsed.
      slim_inputs =
        for %{kind: :tool, wells: [%{text: text}]} <- Timeline.build(index.items, whole),
            do: Jason.decode!(text)

      assert slim_inputs == inputs
    end

    test "a line of the runtime's stdout is found in the log, the setup's lines not counted",
         %{scope: scope} do
      run = projected(scope, runtime_record())

      # Every stream, as Raw reads the log at first: the setup's 24 bytes, then the
      # runtime's lines, with the stderr chunk between its two stdout chunks.
      offsets = for line <- 1..10, do: Record.log_offset(scope, run, 1, line, nil)
      assert offsets == [24, 42, 72, 108, 160, 195, 227, 261, 291, nil]

      # stdout alone: the stderr chunk is not in front of the later lines.
      assert Record.log_offset(scope, run, 1, 5, "stdout") == 141
      assert Record.log_offset(scope, run, 1, 9, "stdout") == 272

      assert Record.log_offset(scope, run, 2, 1, nil) == nil
      assert Record.log_offset(scope, run, 1, 0, nil) == nil
    end
  end

  describe "the query cuts what Timeline.slim/2 cuts" do
    test "on every event of every demo run, the rows are the slim events", %{scope: scope} do
      for name <- ~w(session-with-subagents failed-run running) do
        run = demo(scope, name)
        index = Record.timeline(scope, run)

        whole =
          Repo.all(
            from e in Apiary.Runs.Event,
              where: e.run_id == ^run.id,
              select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
          )
          |> Map.new(&{&1.sequence, Timeline.slim(&1)})

        # jsonb_pretty and Jason indent differently: the wells of JSON are compared parsed.
        strip = fn items ->
          for item <- items do
            wells =
              for well <- Map.get(item, :wells, []) do
                if well.format == :json,
                  do: %{well | text: Jason.decode!(well.text), bytes: nil},
                  else: well
              end

            item = if is_map_key(item, :wells), do: %{item | wells: wells}, else: item

            # The Transcript's response of an old call is a well's JSON too.
            case item do
              %{response: %{text: text} = response} ->
                case Jason.decode(text) do
                  {:ok, value} ->
                    %{item | response: %{response | text: value, bytes: nil, lines: nil}}

                  _ ->
                    item
                end

              _ ->
                item
            end
          end
        end

        rows = Record.items(scope, run, index.items)
        assert strip.(rows) == strip.(Timeline.build(index.items, whole)), name
      end
    end

    test "policy, credentials and lists are cut to a bounded number of bounded strings", %{
      scope: scope
    } do
      run =
        projected(scope, [
          {1, "run.started", started_data()},
          {2, "run.policy_applied",
           %{
             "mode" => "enforce",
             "source" => "config",
             "allow" => for(n <- 1..500, do: "h#{n}." <> String.duplicate("x", 1000)) ++ [7, %{}],
             "deny" => for(n <- 1..60, do: "d#{n}." <> String.duplicate("y", 300)) ++ [7],
             "terminated" => "not a list",
             "credentials" =>
               for(
                 n <- 1..100,
                 do: %{"name" => "c#{n}", "hosts" => for(m <- 1..100, do: "host#{m}.example")}
               ) ++
                 ["junk"]
           }}
        ])

      policy = Record.policy(scope, run)

      assert length(policy.allow) == 50
      assert policy.allow_count == 502
      assert Enum.all?(policy.allow, &(String.length(&1) <= 255))
      assert length(policy.deny) == 50
      assert policy.deny_count == 61
      assert Enum.all?(policy.deny, &(String.length(&1) <= 255))
      assert policy.terminated == [] and policy.terminated_count == 0
      assert length(policy.credentials) == 20
      assert policy.credentials_count == 100
      assert %{"name" => "c1", "hosts" => hosts} = hd(policy.credentials)
      assert length(hosts) == 10
    end

    test "data of the wrong shape reads as absent", %{scope: scope} do
      run =
        projected(scope, [
          {1, "run.started", started_data()},
          {2, "runtime.tool_started",
           %{"tool" => 7, "tool_use_id" => "t", "input" => "not a map"}},
          {3, "runtime.tool_finished",
           %{
             "tool_use_id" => "t",
             "response" => 12,
             "duration_ms" => "soon",
             "interrupted" => "yes"
           }},
          {4, "runtime.result",
           %{"turns" => 1.5, "cost_usd" => "free", "result" => %{}, "duration_ms" => 1.0e300}},
          {5, "run.egress", %{"host" => 5, "port" => "https", "decision" => []}}
        ])

      index = Record.timeline(scope, run)
      items = Record.items(scope, run, index.items)

      assert %{
               tool: "tool",
               summary: nil,
               duration_ms: 1000,
               wells: [%{label: "response", format: :json, text: "12"}]
             } =
               Enum.find(items, &(&1.kind == :tool))

      assert %{turns: nil, cost_usd: nil, duration_ms: nil, text: nil} =
               Enum.find(items, &(&1.kind == :result))

      assert %{connection: %{host: "n/a", port: nil, decision: nil}} =
               Enum.find(items, &(&1.kind == :connection))
    end

    test "a long host reads in the timeline as on its connection's row: 252 bytes, whole characters, and …",
         %{scope: scope} do
      accented = String.duplicate("é", 200) <> ".example"
      plain = String.duplicate("x", 400) <> ".example"
      three_hundred = String.duplicate("a", 292) <> ".example"
      just_over = String.duplicate("o", 256)
      exact = String.duplicate("w", 255)
      machine = String.duplicate("m", 300)
      assert byte_size(three_hundred) == 300

      run =
        projected(scope, [
          {1, "run.started", started_data(%{"host" => machine})},
          {2, "run.egress", egress_data(%{"host" => accented, "decision" => "denied"})},
          {3, "run.egress", egress_data(%{"host" => plain, "decision" => "denied"})},
          {4, "run.egress", egress_data(%{"host" => three_hundred, "decision" => "denied"})},
          {5, "run.egress", egress_data(%{"host" => just_over, "decision" => "denied"})},
          {6, "run.egress", egress_data(%{"host" => exact, "decision" => "denied"})}
        ])

      index = Record.timeline(scope, run)
      items = Record.items(scope, run, index.items)

      rows = Record.connections(scope, run).rows |> Enum.map(& &1.host) |> Enum.sort()
      shown = for %{kind: :connection, connection: %{host: host}} <- items, do: host

      assert Enum.sort(shown) == rows

      # A host longer than 255 bytes, 256 among them, keeps its first 252 on a whole
      # character (126 two-byte ones), then "…"; one of 255 bytes is kept whole.
      assert Enum.sort(shown) ==
               Enum.sort([
                 String.duplicate("é", 126) <> "…",
                 String.duplicate("x", 252) <> "…",
                 String.duplicate("a", 252) <> "…",
                 String.duplicate("o", 252) <> "…",
                 exact
               ])

      # The index groups by the same host, and the machine's name is not a connection's.
      assert index.items |> Enum.map(& &1[:host]) |> Enum.reject(&is_nil/1) |> Enum.sort() ==
               rows

      assert %{host: ^machine} = Enum.find(items, &(&1.kind == :run_started))

      # The query and Timeline.slim/2 agree.
      whole =
        Repo.all(
          from e in Apiary.Runs.Event,
            where: e.run_id == ^run.id,
            select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
        )
        |> Map.new(&{&1.sequence, Timeline.slim(&1)})

      assert items == Timeline.build(index.items, whole)
    end
  end

  describe "the policy lines of the timeline" do
    defp applied_record do
      first = %{
        "mode" => "enforce",
        "source" => "config",
        "allow" => ["api.example.com", "models.example.net"],
        "deny" => ["bad.example.org"],
        "credentials" => [
          %{"name" => "model-provider", "hosts" => ["models.example.net"]},
          %{"name" => "deploy-key", "hosts" => ["api.example.com"]}
        ]
      }

      second = %{
        first
        | "allow" => [
            "api.example.com",
            "cdn.example.com",
            "models.example.net",
            "m2.example.net"
          ],
          "credentials" => [
            %{"name" => "model-provider", "hosts" => ["models.example.net", "m2.example.net"]},
            %{"name" => "deploy-key", "hosts" => ["api.example.com"]}
          ]
      }

      [
        {1, "run.started", started_data()},
        {2, "run.policy_applied", first},
        {3, "run.policy_applied", second}
      ]
    end

    defp policy_lines(scope, run) do
      index = Record.timeline(scope, run)
      for %{kind: :policy_applied} = line <- Record.items(scope, run, index.items), do: line
    end

    test "a line shows the counts and the delta of the event", %{scope: scope} do
      run = projected(scope, applied_record())
      index = Record.timeline(scope, run)

      assert [first, again] = policy_lines(scope, run)
      assert first.allowed_hosts == 2 and first.denied_hosts == 1
      assert again.allowed_hosts == 4

      assert %{added: ["cdn.example.com", "m2.example.net"], added_count: 2, removed: []} =
               again.delta

      # These members of the event are not on the line.
      for key <- ~w(credentials allow allow_first allow_first_count)a do
        refute Map.has_key?(again, key)
      end

      # The line is what building it from whole events makes of it.
      whole =
        Repo.all(
          from e in Apiary.Runs.Event,
            where: e.run_id == ^run.id,
            select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
        )
        |> Map.new(&{&1.sequence, Timeline.slim(&1)})

      assert Record.items(scope, run, index.items) == Timeline.build(index.items, whole)
    end

    # The record of `applied_record/0` with hosts in `terminated` and in the hosts of its
    # tools.
    defp terminated_record do
      for {sequence, type, data} <- applied_record() do
        if type == "run.policy_applied" do
          {sequence, type,
           Map.merge(data, %{
             "terminated" => ["models.example.net", "files.example.com"],
             "tools" => [
               %{
                 "name" => "files",
                 "argument" => "acme/shop",
                 "hosts" => ["files.example.com", "models.example.net"]
               },
               %{"name" => "models", "hosts" => ["models.example.net"]}
             ]
           })}
        else
          {sequence, type, data}
        end
      end
    end

    test "a line shows the hosts it terminates and its tools serve", %{scope: scope} do
      run = projected(scope, terminated_record())

      assert [first, _again] = policy_lines(scope, run)
      assert first.terminated == ["models.example.net", "files.example.com"]
      assert first.terminated_count == 2

      assert [%{hosts: ["files.example.com", "models.example.net"]}, %{hosts: hosts}] =
               first.tools

      assert hosts == ["models.example.net"]
    end
  end

  describe "read budgets" do
    # What a read costs this server is set by the number of rows, never by what Forager
    # put in them. The window of 300 calls with 512 KiB payloads, which writes some
    # 460 MiB, is in `Apiary.Runs.RecordBudgetTest`, a module that runs alone.
    test "Show all reads one item, cut at 512 KB by the database", %{scope: scope} do
      huge = String.duplicate("a", 1024 * 1024) <> "THE-END"

      run =
        projected(scope, [
          {1, "run.started", started_data()},
          {2, "runtime.tool_started",
           %{"tool" => "Bash", "tool_use_id" => "t", "input" => %{"command" => "x"}}},
          {3, "runtime.tool_finished",
           %{"tool" => "Bash", "tool_use_id" => "t", "response" => huge}}
        ])

      index = Record.timeline(scope, run)
      light = Enum.filter(index.items, &(&1.seq == 2))

      assert [%{wells: [_, %{text: text, bytes: bytes, cut: true}]}] =
               Record.items(scope, run, light)

      assert byte_size(text) == Timeline.well_limit()
      assert bytes == byte_size(huge)

      assert [%{full: true, wells: [_, %{text: text, cut: true}]}] =
               Record.items(scope, run, light, full: [2])

      assert byte_size(text) == Timeline.full_limit()
    end

    test "one call with 50,000 connections inside it reads at most 102 rows", %{scope: scope} do
      run = run_fixture(scope)
      now = DateTime.utc_now()

      rows =
        [
          {1, "dev.qory.runtime.tool_started",
           %{"tool" => "Bash", "tool_use_id" => "t", "input" => %{"command" => "fetch"}}}
        ] ++
          for(
            n <- 2..50_001,
            do: {n, "dev.qory.run.egress", egress_data(%{"host" => "h#{rem(n, 50)}.example"})}
          )

      rows
      |> Enum.map(fn {sequence, type, data} ->
        %{
          id: Ecto.UUID.bingenerate(),
          organisation_id: Ecto.UUID.dump!(run.organisation_id),
          workspace_id: Ecto.UUID.dump!(run.workspace_id),
          run_id: Ecto.UUID.dump!(run.id),
          sequence: sequence,
          node_event_id: Ecto.UUID.bingenerate(),
          type: type,
          time: now,
          data: data,
          received_at: now,
          projected_at: now
        }
      end)
      |> Enum.chunk_every(5_000)
      |> Enum.each(&Repo.insert_all("events", &1))

      index = Record.timeline(scope, run)
      assert [%{seq: 1, inner_count: 50_000} = item] = index.items

      {items, reads} = count_reads(fn -> Record.items(scope, run, [item]) end)

      IO.puts(
        "\n[budget] 1 call + 50,000 connections: #{reads.queries} queries, #{reads.rows} rows"
      )

      assert [%{connections: connections, connections_count: 50_000}] = items
      assert length(connections) == 100
      assert reads.rows <= 102, "read #{reads.rows} rows"
    end
  end

  # The queries this process makes while `fun` runs, and the rows they answer.
  defp count_reads(fun) do
    handler = {__MODULE__, make_ref()}
    parent = self()
    counter = :counters.new(2, [])

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        if self() == parent do
          :counters.add(counter, 1, 1)

          case metadata[:result] do
            {:ok, %{num_rows: rows}} when is_integer(rows) -> :counters.add(counter, 2, rows)
            _ -> :ok
          end
        end
      end,
      nil
    )

    try do
      result = fun.()
      {result, %{queries: :counters.get(counter, 1), rows: :counters.get(counter, 2)}}
    after
      :telemetry.detach(handler)
    end
  end
end

defmodule Apiary.PolicyTest do
  use Apiary.DataCase, async: true

  # The security policy: left out of a run without the security feature.
  @moduletag needs: :security

  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Apiary.RunListFixtures

  alias Apiary.Policy
  alias Apiary.Policy.{Change, Error, Rule, RunConfiguration, Schema}
  alias Apiary.Runs.{Connection, Target}

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  defp target_fixture(scope, path \\ "acme/site") do
    Apiary.NodesFixtures.target_fixture(%{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      system: "github.example",
      path: path,
      first_seen_at: DateTime.utc_now()
    })
  end

  defp current!(scope, holder) do
    {:ok, configuration} = Policy.current_configuration(scope, holder)
    configuration
  end

  defp policy(%RunConfiguration{document: document}),
    do: Jason.decode!(document)["security_policy"]

  describe "the mode" do
    test "is observe until it is set; version 1 is there from the creation, and the first change is version 2",
         %{scope: scope} do
      assert Policy.get_mode(scope) == "observe"
      assert Policy.managed?(scope)
      assert %{version: 1, changed_by_id: nil} = first = current!(scope, nil)

      assert policy(first)["egress"] == %{
               "mode" => "observe",
               "allow" => [],
               "allow_first" => ["api.anthropic.com"]
             }

      assert %{in_force: digest, drift: false} = Policy.digests(scope, run_fixture(scope))
      assert digest == first.digest

      assert {:ok, "enforce"} = Policy.set_mode(scope, "enforce")
      assert Policy.get_mode(scope) == "enforce"
      assert %{version: 2, audit_entry_id: change_id} = second = current!(scope, nil)
      assert is_binary(change_id)
      assert policy(second)["egress"]["mode"] == "enforce"
      assert second.changed_by_id == scope.user.id

      assert {:error, %Error{reason: :invalid, field: :mode}} = Policy.set_mode(scope, "log")
      assert {:ok, "enforce"} = Policy.set_mode(scope, "enforce")
      assert %{total: 2} = Policy.list_changes(scope, nil)
    end

    test "with no row, a read renders and stores nothing, and the first change is version 1",
         %{scope: scope} do
      no_policy_version!(scope.workspace)

      assert {:error, %Error{reason: :unmanaged}} = Policy.current_configuration(scope, nil)

      assert {:error, %Error{reason: :unmanaged}} =
               Policy.current_configuration(scope, target_fixture(scope))

      assert %{in_force: nil, drift: false} = Policy.digests(scope, run_fixture(scope))

      assert {:error, %Error{reason: :not_found}} =
               Policy.configuration_for_digest(scope, nil, "sha256=" <> String.duplicate("0", 64))

      refute Repo.exists?(
               from c in RunConfiguration, where: c.workspace_id == ^scope.workspace.id
             )

      refute Policy.managed?(scope)

      assert {:ok, "enforce"} = Policy.set_mode(scope, "enforce")
      assert Policy.get_mode(scope) == "enforce"
      assert %{version: 1, audit_entry_id: change_id} = first = current!(scope, nil)
      assert is_binary(change_id)
      assert policy(first)["egress"]["mode"] == "enforce"
      assert first.changed_by_id == scope.user.id

      assert {:error, %Error{reason: :invalid, field: :mode}} = Policy.set_mode(scope, "log")
      assert {:ok, "enforce"} = Policy.set_mode(scope, "enforce")
      assert %{total: 1} = Policy.list_changes(scope, nil)
    end

    test "a change writes its audit entry, which the configuration it rendered names", %{
      scope: scope
    } do
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})

      assert [
               %Apiary.Audit.Entry{
                 id: id,
                 action: "security_policy.edit",
                 details: %{"change" => "rule_added", "subject" => "api.example", "version" => 2}
               }
             ] =
               Repo.all(
                 from e in Apiary.Audit.Entry,
                   where: e.workspace_id == ^scope.workspace.id and like(e.action, "security%"),
                   where: fragment("?->>'change' = 'rule_added'", e.details)
               )

      assert %{version: 2, audit_entry_id: ^id} = current!(scope, nil)
    end
  end

  describe "a target's mode" do
    setup %{scope: scope} do
      %{target: target_fixture(scope), other: target_fixture(scope, "acme/docs")}
    end

    test "follows the workspace until it sets its own, and goes back by :inherit", ctx do
      %{scope: scope, target: target} = ctx

      assert Policy.get_mode(scope, nil) == "observe"
      assert Policy.get_mode(scope, :workspace) == "observe"

      assert Policy.get_mode(scope, target) == %{
               mode: "observe",
               own: nil,
               workspace: "observe",
               floor: false
             }

      assert %{mode: "observe", mode_source: :workspace} = Policy.effective(scope, target)

      assert {:ok, %{mode: "enforce", own: "enforce", workspace: "observe"}} =
               Policy.set_mode(scope, target, "enforce")

      assert Policy.get_mode(scope, target) == %{
               mode: "enforce",
               own: "enforce",
               workspace: "observe",
               floor: false
             }

      assert Policy.get_mode(scope) == "observe"
      assert %{mode: "enforce", mode_source: :target} = Policy.effective(scope, target)
      assert %{mode: "observe", mode_source: :workspace} = Policy.effective(scope, nil)
      assert %{mode: "observe", mode_source: :workspace} = Policy.effective(scope, ctx.other)

      # A target with only a mode of its own has a configuration of its own.
      own = current!(scope, target)
      assert own.target_id == target.id
      assert policy(own)["egress"]["mode"] == "enforce"
      assert policy(current!(scope, nil))["egress"]["mode"] == "observe"
      assert current!(scope, ctx.other).target_id == nil

      assert {:ok, %{mode: "observe", own: nil}} = Policy.set_mode(scope, target, "inherit")
      assert %{version: 2} = own = current!(scope, target)
      assert policy(own)["egress"]["mode"] == "observe"

      assert {:ok, %{own: "observe"}} = Policy.set_mode(scope, target, "observe")
      # The same bytes: a change, and no new version.
      assert %{version: 2} = current!(scope, target)
      assert {:ok, %{own: nil}} = Policy.set_mode(scope, target, :inherit)

      assert [
               %{target: %{path: "acme/docs"}, own_mode: nil, mode: "observe"},
               %{target: %{path: "acme/site"}, own_mode: nil, mode: "observe"}
             ] = Policy.list_targets(scope)
    end

    test "a workspace's change moves the targets that follow it and leaves the others", ctx do
      %{scope: scope, target: target, other: other} = ctx
      {:ok, _} = Policy.set_mode(scope, target, "observe")
      {:ok, _} = Policy.allow(scope, other, %{host: "mcp.example"})
      kept = current!(scope, target)
      followed = current!(scope, other)

      assert {:ok, "enforce"} = Policy.set_mode(scope, nil, "enforce")

      assert current!(scope, target).id == kept.id
      assert %{mode: "observe", mode_source: :target} = Policy.effective(scope, target)

      moved = current!(scope, other)
      assert moved.version == followed.version + 1
      assert policy(moved)["egress"]["mode"] == "enforce"
      assert policy(current!(scope, nil))["egress"]["mode"] == "enforce"

      # Inherit follows a later change of the workspace, too.
      {:ok, _} = Policy.set_mode(scope, target, :inherit)
      assert policy(current!(scope, target))["egress"]["mode"] == "enforce"
      {:ok, _} = Policy.set_mode(scope, "observe")
      assert policy(current!(scope, target))["egress"]["mode"] == "observe"

      assert [%{own_mode: nil, mode: "observe"}, %{own_mode: nil, mode: "observe"}] =
               Policy.list_targets(scope)
    end

    test "is a change in the target's history, and its diff says from what to what", ctx do
      %{scope: scope, target: target} = ctx
      Policy.subscribe(scope)
      {:ok, _} = Policy.set_mode(scope, target, "enforce")

      target_id = target.id
      assert_receive {:policy_changed, %{target_id: ^target_id, action: "mode_changed"}}

      {:ok, _} = Policy.set_mode(scope, "enforce")
      {:ok, _} = Policy.set_mode(scope, target, :inherit)
      # Setting what is set already is no change.
      {:ok, _} = Policy.set_mode(scope, target, :inherit)

      assert %{items: [back, first], total: 2} = Policy.list_changes(scope, target)
      assert first.action == "mode_changed" and first.version_after == 1

      assert %{mode: {"inherit", "enforce"}, added: [], removed: [], changed: []} =
               Policy.diff(first)

      assert %{mode: {"enforce", "inherit"}} = Policy.diff(back)
      # The target's bytes did not change when it went back to a workspace that enforces.
      assert back.version_after == 1

      # The workspace's change is the workspace's, not the target's.
      assert %{
               items: [%{action: "mode_changed"} = workspace, %{action: "first_version"}],
               total: 2
             } =
               Policy.list_changes(scope, nil)

      assert %{mode: {"observe", "enforce"}} = Policy.diff(workspace)

      # A rule's change in the target does not read as a change of mode.
      {:ok, _} = Policy.allow(scope, target, %{host: "mcp.example"})
      %{items: [rule | _]} = Policy.list_changes(scope, target)
      assert %{mode: nil, added: [%{"host" => "mcp.example"}]} = Policy.diff(rule)
    end

    test "is an owner's or an admin's to set; what is no mode is refused; it makes the workspace managed",
         ctx do
      %{scope: scope, target: target} = ctx
      %{scope: member} = member_fixture(scope)

      assert {:error, %Error{reason: :forbidden}} =
               Policy.set_mode(member, target, "enforce")

      assert {:error, %Error{reason: :forbidden}} =
               Policy.set_mode(member, target, :inherit)

      assert {:error, %Error{reason: :invalid, field: :mode}} =
               Policy.set_mode(scope, target, "log")

      assert {:error, %Error{reason: :invalid, field: :mode}} =
               Policy.set_mode(scope, nil, :inherit)

      assert %{version: 1} = current!(scope, nil)
      assert %{target_id: nil} = current!(scope, target)

      assert {:ok, _} = Policy.set_mode(scope, target, "enforce")
      assert %{version: 1} = current!(scope, nil)
      assert current!(scope, target).target_id == target.id
    end

    test "a locked rule of the workspace holds under the target's own mode", ctx do
      %{scope: scope, target: target} = ctx
      {:ok, _} = Policy.deny(scope, nil, %{host: "mcp.example", locked: true})
      {:ok, _} = Policy.allow(scope, target, %{host: "mcp.example"})
      {:ok, _} = Policy.allow(scope, target, %{host: "api.example"})

      for mode <- ["observe", "enforce"] do
        {:ok, _} = Policy.set_mode(scope, target, mode)

        # The locked deny is in the document's deny list under either mode: the gateway
        # decides it first, so the target is denied mcp.example while it observes too.
        assert policy(current!(scope, target))["egress"] == %{
                 "mode" => mode,
                 "allow" => ["api.example"],
                 "allow_first" => ["api.anthropic.com"],
                 "deny" => ["mcp.example"]
               }
      end
    end

    test "another workspace's target is not found, and an unknown one follows the workspace",
         ctx do
      %{scope: other} = sign_up_fixture()

      assert {:error, %Error{reason: :not_found}} =
               Policy.set_mode(other, ctx.target, "enforce")

      assert Policy.get_mode(other, ctx.target) == %{
               mode: "observe",
               own: nil,
               workspace: "observe",
               floor: false
             }

      assert Repo.get!(Target, ctx.target.id).egress_mode == nil
    end

    test "the database takes observe, enforce or null and nothing else", ctx do
      assert_raise Postgrex.Error, ~r/targets_egress_mode_check/, fn ->
        Repo.query!("UPDATE targets SET egress_mode = 'log' WHERE id = $1", [
          Ecto.UUID.dump!(ctx.target.id)
        ])
      end
    end

    test "the export says the mode in force for the target", ctx do
      {:ok, _} = Policy.set_mode(ctx.scope, ctx.target, "enforce")
      assert {:ok, %{forager_file: forager_file}} = Policy.export(ctx.scope, ctx.target)
      assert forager_file =~ "mode: enforce"
      assert {:ok, %{forager_file: workspace_file}} = Policy.export(ctx.scope, nil)
      assert workspace_file =~ "mode: observe"
    end
  end

  describe "mode_summary/1" do
    test "is managed, the workspace's mode and the targets' own modes, in one query", %{
      scope: scope
    } do
      assert Policy.mode_summary(scope) == %{
               managed?: true,
               mode: "observe",
               own_modes: [],
               floor: false
             }

      site = target_fixture(scope)
      docs = target_fixture(scope, "acme/docs")
      _plain = target_fixture(scope, "acme/plain")
      {:ok, _} = Policy.set_mode(scope, "enforce")
      {:ok, _} = Policy.set_mode(scope, site, "observe")
      {:ok, _} = Policy.set_mode(scope, docs, "enforce")

      handler = "mode-summary-#{System.unique_integer()}"
      parent = self()

      # The core's one query, of the workspace and its targets; what the edition reads of
      # the level above the workspace (`Apiary.Policy.Above`) is its own.
      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == parent and meta.source in ["workspaces", "targets"],
            do: send(parent, :query)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      summary = Policy.mode_summary(scope)
      assert_received :query
      refute_received :query

      assert %{managed?: true, mode: "enforce", own_modes: own} = summary
      assert Enum.sort(own) == ["enforce", "observe"]

      %{scope: other} = sign_up_fixture()
      no_policy_version!(other.workspace)

      assert Policy.mode_summary(other) == %{
               managed?: false,
               mode: "observe",
               own_modes: [],
               floor: false
             }
    end
  end

  describe "rules" do
    test "a rule is added, changed and removed, each a change and a version", %{scope: scope} do
      Policy.subscribe(scope)

      assert {:ok, %Rule{host: "api.example", action: "allow", paths: nil}} =
               Policy.allow(scope, nil, %{"host" => " API.example "})

      workspace_id = scope.workspace.id

      assert_receive {:policy_changed,
                      %{workspace_id: ^workspace_id, target_id: nil, action: "rule_added"}}

      assert {:ok, %Rule{paths: ["/a", "/b/*"]} = rule} =
               Policy.allow(scope, :workspace, %{host: "api.example", paths: "/a\n/b/*\n"})

      assert [%Rule{host: "api.example"}] = Policy.list_rules(scope, nil)

      assert policy(current!(scope, nil))["egress"] == %{
               "mode" => "observe",
               "allow" => ["api.example"],
               "allow_first" => ["api.anthropic.com"],
               "paths" => %{"api.example" => ["/a", "/b/*"]}
             }

      assert {:ok, %Rule{}} = Policy.remove_rule(scope, rule.id)
      assert [] = Policy.list_rules(scope, nil)

      assert %{items: [removed, changed, added, %{action: "first_version"}], total: 4} =
               Policy.list_changes(scope, nil)

      assert [added.action, changed.action, removed.action] ==
               ~w(rule_added rule_changed rule_removed)

      assert Enum.all?([added, changed, removed], &(&1.subject == "api.example"))
      assert Enum.all?([added, changed, removed], &(&1.changed_by.id == scope.user.id))
      assert [added.version_after, changed.version_after, removed.version_after] == [2, 3, 4]

      assert %{added: [%{"host" => "api.example"}], removed: [], changed: [], mode: nil} =
               Policy.diff(added)

      assert %{changed: [{%{"paths" => nil}, %{"paths" => ["/a", "/b/*"]}}]} =
               Policy.diff(changed)

      assert %{removed: [%{"host" => "api.example"}]} = Policy.diff(removed)
    end

    test "the same rule again changes nothing and records nothing", %{scope: scope} do
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})

      assert %{total: 2} = Policy.list_changes(scope, nil)
      assert %{version: 2} = current!(scope, nil)
    end

    test "a change that renders the same bytes writes a change and no version", %{scope: scope} do
      {:ok, rule} = Policy.allow(scope, nil, %{host: "api.example"})

      assert %{total: 2, items: [%Change{version_after: 2} | _]} = Policy.list_changes(scope, nil)
      assert %{version: 2, changed_by_id: changed_by} = current!(scope, nil)
      assert changed_by == scope.user.id

      # A lock holds against targets and leaves the workspace's document as it was.
      {:ok, _rule} = Policy.lock(scope, rule)

      assert %{total: 3, items: [%Change{action: "rule_locked", version_after: 2} | _]} =
               Policy.list_changes(scope, nil)

      assert %{version: 2} = current!(scope, nil)

      {:ok, _rule} = Policy.allow(scope, nil, %{host: "cdn.example"})
      assert %{version: 3} = current!(scope, nil)
      assert %{total: 3} = Policy.list_configurations(scope, nil)
    end

    test "what is not in the contract's grammar is refused with a sentence", %{scope: scope} do
      for host <- [
            "https://api.example",
            "api.example:443",
            "api.example/path",
            "*.*.example",
            ""
          ] do
        assert {:error, %Error{reason: :invalid, field: :host, message: message}} =
                 Policy.allow(scope, nil, %{host: host})

        assert message =~ "host"
      end

      assert {:error, %Error{field: :paths}} =
               Policy.allow(scope, nil, %{host: "api.example", paths: ["no-slash"]})

      assert {:error, %Error{field: :paths}} =
               Policy.allow(scope, nil, %{host: "api.example", paths: ["/a/*/b"]})

      assert [] = Policy.list_rules(scope, nil)
      assert %{total: 1, items: [%{action: "first_version"}]} = Policy.list_changes(scope, nil)
    end

    test "a rule is a host rule: a credential is refused, and nothing is written", %{
      scope: scope
    } do
      for kind <- ["credential", :credential] do
        assert {:error, %Error{reason: :invalid, field: :kind}} =
                 Policy.allow(scope, nil, %{kind: kind, name: "model"})

        assert {:error, %Error{reason: :invalid, field: :kind}} =
                 Policy.deny(scope, nil, %{kind: kind, name: "model"})
      end

      assert [] = Policy.list_rules(scope, nil)
      assert %{total: 1, items: [%{action: "first_version"}]} = Policy.list_changes(scope, nil)
    end

    test "the run configuration selects no credential, and the contract's schema accepts it",
         %{scope: scope} do
      target = target_fixture(scope)
      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/acme/shop.git/*"]})
      {:ok, _} = Policy.deny(scope, nil, %{host: "tracker.example", locked: true})
      {:ok, _} = Policy.allow(scope, target, %{host: "mcp.example"})

      for holder <- [nil, target] do
        %{document: document} = current!(scope, holder)
        assert :ok = Schema.validate(document)

        assert %{"version" => 1, "security_policy" => policy} = Jason.decode!(document)
        assert Map.keys(policy) == ["egress", "version"]
        refute document =~ "credential"
        refute Map.has_key?(Policy.effective(scope, holder), :credentials)
      end
    end

    test "an exact deny under an allowed suffix is accepted and written to deny", %{scope: scope} do
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "*.s.example"})
      before = current!(scope, nil)

      assert {:ok, %Rule{action: "deny", host: "a.s.example"}} =
               Policy.deny(scope, nil, %{host: "a.s.example"})

      assert current!(scope, nil).version == before.version + 1

      assert policy(current!(scope, nil))["egress"] == %{
               "mode" => "observe",
               "allow" => ["*.s.example"],
               "allow_first" => ["api.anthropic.com"],
               "deny" => ["a.s.example"]
             }

      assert %{total: 3} = Policy.list_changes(scope, nil)
    end

    test "a deny of a host nothing allows renders a version: it holds under observe", %{
      scope: scope
    } do
      {:ok, _rule} = Policy.deny(scope, nil, %{host: "ads.example"})

      assert %{version: 2} = current!(scope, nil)

      assert policy(current!(scope, nil))["egress"] == %{
               "mode" => "observe",
               "allow" => [],
               "allow_first" => ["api.anthropic.com"],
               "deny" => ["ads.example"]
             }
    end

    test "a workspace change a target's rules cannot take is refused and names it", %{
      scope: scope
    } do
      target = target_fixture(scope)
      {:ok, _rule} = Policy.allow(scope, target, %{host: "git.example", paths: ["/a"]})

      assert {:error, %Error{reason: :conflict, message: message}} =
               Policy.allow(scope, nil, %{host: "*.example", paths: ["/b"]})

      assert message =~ "In the policy of the repository github.example/acme/site"
      assert [] = Policy.list_rules(scope, nil)
    end
  end

  describe "what is not named stays" do
    test "allowing a host held to paths again does not open it; every path is said", %{
      scope: scope
    } do
      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/a"]})

      assert {:ok, %Rule{paths: ["/a"]}} = Policy.allow(scope, nil, %{host: "git.example"})

      assert {:ok, %Rule{paths: ["/a"]}} =
               Policy.allow(scope, nil, %{host: "git.example", paths: " \n "})

      assert {:ok, %Rule{paths: ["/a"]}} =
               Policy.allow(scope, nil, %{host: "git.example", paths: ""})

      assert %{total: 2} = Policy.list_changes(scope, nil)

      assert {:ok, %Rule{paths: nil}} =
               Policy.allow(scope, nil, %{host: "git.example", paths: nil})

      assert {:ok, %Rule{paths: []}} = Policy.allow(scope, nil, %{host: "git.example", paths: []})

      # A deny takes the host whole, and an allow after it starts from every path.
      assert {:ok, %Rule{action: "deny", paths: nil}} =
               Policy.deny(scope, nil, %{host: "git.example"})

      assert {:ok, %Rule{action: "allow", paths: nil}} =
               Policy.allow(scope, nil, %{host: "git.example"})

      # A new rule with an empty paths field is on every path.
      assert {:ok, %Rule{paths: nil}} =
               Policy.allow(scope, nil, %{host: "new.example", paths: ""})
    end
  end

  describe "bounds" do
    test "a list holds at most 500 rules", %{scope: scope} do
      now = DateTime.utc_now()

      rows =
        for n <- 1..500 do
          %{
            id: Ecto.UUID.generate(),
            organisation_id: scope.organisation.id,
            workspace_id: scope.workspace.id,
            kind: "host",
            action: "allow",
            host: "h#{n}.example",
            locked: false,
            inserted_at: now,
            updated_at: now
          }
        end

      Repo.insert_all(Rule, rows)

      assert {:error, %Error{reason: :invalid, message: message}} =
               Policy.allow(scope, nil, %{host: "one-more.example"})

      assert message =~ "500 rules"
      # A rule that is there is still changed, and a target has a list of its own.
      assert {:ok, %Rule{}} = Policy.deny(scope, nil, %{host: "h1.example"})

      assert {:ok, %Rule{}} =
               Policy.allow(scope, target_fixture(scope), %{host: "one-more.example"})
    end

    test "a rule holds at most 100 paths", %{scope: scope} do
      assert {:error, %Error{field: :paths, message: message}} =
               Policy.allow(scope, nil, %{
                 host: "git.example",
                 paths: for(n <- 1..101, do: "/p/#{n}")
               })

      assert message =~ "at most 100"
    end

    test "a document over 1 MiB, more than the gateway reads, is a refused change", %{
      scope: scope
    } do
      paths = fn n -> for m <- 1..100, do: "/" <> String.duplicate("a", 1000) <> "/#{n}/#{m}" end

      for n <- 1..10,
          do: {:ok, _} = Policy.allow(scope, nil, %{host: "h#{n}.example", paths: paths.(n)})

      {:ok, before} = Policy.current_configuration(scope, nil)
      assert byte_size(before.document) < 1_048_576

      assert {:error, %Error{reason: :invalid_document, message: message}} =
               Policy.allow(scope, nil, %{host: "h11.example", paths: paths.(11)})

      assert message =~ "over 1 MiB"
      assert length(Policy.list_rules(scope, nil)) == 10
      assert {:ok, %{id: id}} = Policy.current_configuration(scope, nil)
      assert id == before.id
    end
  end

  describe "under the workspace's lock" do
    test "a rule removed in the meantime is not found, by remove, lock and unlock", %{
      scope: scope
    } do
      {:ok, rule} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _} = Policy.remove_rule(scope, rule)

      # The caller still holds the struct it read before.
      assert {:error, %Error{reason: :not_found}} = Policy.remove_rule(scope, rule)
      assert {:error, %Error{reason: :not_found}} = Policy.lock(scope, rule)
      assert {:error, %Error{reason: :not_found}} = Policy.unlock(scope, rule)
    end

    test "a member holding a rule from before it was locked cannot remove it", %{scope: scope} do
      %{scope: member} = member_fixture(scope)
      {:ok, stale} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _locked} = Policy.lock(scope, stale)

      assert {:error, %Error{reason: :forbidden}} = Policy.remove_rule(member, stale)
      assert [%Rule{locked: true}] = Policy.list_rules(scope, nil)
    end

    test "the workspace's row is locked without blocking the receiver's inserts", %{scope: scope} do
      # FOR NO KEY UPDATE does not conflict with the FOR KEY SHARE a foreign key takes;
      # FOR UPDATE would. Said by the query, since two transactions do not meet in a sandbox.
      handler = "policy-lock-#{System.unique_integer()}"
      parent = self()

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == parent and query =~ "FOR ", do: send(parent, {:lock, query})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _} = Policy.current_configuration(scope, nil)

      locks = collect_locks([])

      # The organisation rows come first, `FOR SHARE`, as the lock order has them
      # (docs/access.md), then the workspace's, `FOR NO KEY UPDATE`; none is `FOR UPDATE`.
      assert Enum.any?(locks, &(&1 =~ ~s("workspaces") and &1 =~ "FOR NO KEY UPDATE"))
      refute Enum.any?(locks, &(&1 =~ ~r/(?<!NO KEY )FOR UPDATE/))
    end
  end

  defp collect_locks(acc) do
    receive do
      {:lock, query} -> collect_locks([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "targets" do
    test "a target without rules is served the baseline's; with rules, its own", %{
      scope: scope
    } do
      target = target_fixture(scope)
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})

      baseline = current!(scope, nil)
      assert current!(scope, target).id == baseline.id

      {:ok, _rule} = Policy.allow(scope, target, %{host: "mcp.example"})
      own = current!(scope, target)
      assert own.target_id == target.id
      assert own.version == 1
      assert policy(own)["egress"]["allow"] == ["api.example", "mcp.example"]
      assert current!(scope, nil).id == baseline.id

      # A change of the workspace renders the target again.
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "cdn.example"})
      assert %{version: 2} = own = current!(scope, target)
      assert policy(own)["egress"]["allow"] == ["api.example", "cdn.example", "mcp.example"]

      # The target's last rule goes: its next version says what the baseline says.
      [rule] = Policy.list_rules(scope, target)
      {:ok, _rule} = Policy.remove_rule(scope, rule)
      assert %{version: 3, target_id: target_id} = own = current!(scope, target)
      assert target_id == target.id
      assert own.digest == current!(scope, nil).digest

      assert %{total: 2} = Policy.list_changes(scope, target)
      assert %{total: 3} = Policy.list_changes(scope, nil)
      assert %{total: 5} = Policy.list_changes(scope, :all)

      assert [%{target: %Target{}, rule_count: 0}] = Policy.list_targets(scope)
    end

    test "the effective policy says where each entry came from", %{scope: scope} do
      target = target_fixture(scope)
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _rule} = Policy.deny(scope, nil, %{host: "mcp.example", locked: true})
      {:ok, _rule} = Policy.deny(scope, target, %{host: "api.example"})
      {:ok, _rule} = Policy.allow(scope, target, %{host: "mcp.example"})

      effective = Policy.effective(scope, target)
      assert effective.allow == []

      assert [
               %{host: "api.example", source: :workspace, in_force: false},
               %{host: "api.example", source: :target, in_force: true},
               %{host: "mcp.example", source: :workspace, locked: true, in_force: true},
               %{
                 host: "mcp.example",
                 source: :target,
                 in_force: false,
                 overridden_by: %{locked: true}
               }
             ] = effective.entries

      assert Policy.effective(scope, nil).allow == ["api.example"]
    end

    test "versions are read by number and by digest", %{scope: scope} do
      target = target_fixture(scope)
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})
      baseline = current!(scope, nil)

      assert {:ok, %{id: id}} = Policy.get_configuration(scope, nil, "2")
      assert id == baseline.id
      assert {:ok, %{version: 1}} = Policy.get_configuration(scope, nil, 1)
      assert {:error, %Error{reason: :not_found}} = Policy.get_configuration(scope, nil, 3)
      assert {:error, %Error{reason: :not_found}} = Policy.get_configuration(scope, nil, "x")

      # A run of a target without rules reported the baseline's digest.
      assert {:ok, %{id: ^id}} =
               Policy.configuration_for_digest(scope, target, baseline.digest)

      assert {:ok, %{id: ^id}} = Policy.configuration_for_digest(scope, nil, baseline.digest)

      assert {:error, %Error{reason: :not_found}} =
               Policy.configuration_for_digest(scope, nil, "sha256=" <> String.duplicate("0", 64))

      assert {:error, %Error{reason: :not_found}} =
               Policy.configuration_for_digest(scope, nil, nil)
    end
  end

  describe "bulk reads" do
    setup %{scope: scope} do
      site = target_fixture(scope)
      docs = target_fixture(scope, "acme/docs")
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _} = Policy.allow(scope, site, %{host: "mcp.example"})
      {:ok, _} = Policy.allow(scope, nil, %{host: "cdn.example"})
      %{site: site, docs: docs}
    end

    test "newest_versions/2: one per holder with a configuration of its own, no documents", ctx do
      versions =
        Policy.newest_versions(ctx.scope, [
          nil,
          ctx.site,
          ctx.docs.id,
          "not-an-id",
          Ecto.UUID.generate()
        ])

      assert Map.keys(versions) |> Enum.sort() == Enum.sort([nil, ctx.site.id])
      assert %RunConfiguration{version: 3, document: nil, digest: "sha256=" <> _} = versions[nil]
      assert %RunConfiguration{version: 2, document: nil} = versions[ctx.site.id]
      assert versions[nil].digest == current!(ctx.scope, nil).digest

      assert Map.keys(Policy.newest_versions(ctx.scope, [:workspace])) == [nil]
      assert Policy.newest_versions(ctx.scope, [ctx.site]) |> Map.keys() == [ctx.site.id]
      assert Policy.newest_versions(ctx.scope, []) == %{}
    end

    test "configurations_for_changes/2: what each change rendered, the baseline's first", ctx do
      %{items: [cdn, mcp, api, %{action: "first_version"}]} = Policy.list_changes(ctx.scope, :all)
      by_change = Policy.configurations_for_changes(ctx.scope, [cdn.id, mcp.id, api.id, "x"])

      assert [%{target_id: nil, version: 2, document: nil}] = by_change[api.id]
      assert [%{target_id: site_id, version: 1}] = by_change[mcp.id]
      assert site_id == ctx.site.id
      # The workspace's second rule rendered the baseline and the target that has rules.
      assert [%{target_id: nil, version: 3}, %{target_id: ^site_id, version: 2}] =
               by_change[cdn.id]

      # A change that rendered the same bytes has no key: a lock leaves the workspace's
      # document as it was.
      {:ok, _} = Policy.lock(ctx.scope, hd(Policy.list_rules(ctx.scope, nil)))
      %{items: [same | _]} = Policy.list_changes(ctx.scope, nil)
      assert Policy.configurations_for_changes(ctx.scope, [same.id]) == %{}
    end

    test "last_changes/2: the newest change of each holder, who made it, no rule sets", ctx do
      changes = Policy.last_changes(ctx.scope, [nil, ctx.site, ctx.docs])

      assert Map.keys(changes) |> Enum.sort() == Enum.sort([nil, ctx.site.id])

      assert %Change{subject: "cdn.example", before: nil, after: nil, version_after: 3} =
               changes[nil]

      assert changes[nil].changed_by.id == ctx.scope.user.id
      assert %Change{subject: "mcp.example"} = changes[ctx.site.id]
    end

    test "another workspace reads none of it", ctx do
      %{scope: other} = sign_up_fixture()
      %{items: changes} = Policy.list_changes(ctx.scope, :all)

      # Only its version 1, and nothing of the target.
      assert [nil] = Map.keys(Policy.newest_versions(other, [nil, ctx.site]))
      assert %{nil => %{action: "first_version"}} = Policy.last_changes(other, [nil, ctx.site.id])
      assert map_size(Policy.last_changes(other, [nil, ctx.site.id])) == 1
      assert Policy.configurations_for_changes(other, Enum.map(changes, & &1.id)) == %{}
    end
  end

  describe "who may" do
    test "a member edits; only an owner locks, unlocks, changes or removes a locked rule", %{
      scope: scope
    } do
      %{scope: member} = member_fixture(scope)

      assert {:ok, rule} = Policy.allow(member, nil, %{host: "api.example"})

      assert {:error, %Error{reason: :forbidden}} = Policy.lock(member, rule)

      assert {:error, %Error{reason: :forbidden}} =
               Policy.allow(member, nil, %{host: "b.example", locked: true})

      assert {:ok, %Rule{locked: true} = rule} = Policy.lock(scope, rule)

      assert {:error, %Error{reason: :forbidden, message: message}} =
               Policy.deny(member, nil, %{host: "api.example"})

      assert message =~ "locked"
      assert {:error, %Error{reason: :forbidden}} = Policy.remove_rule(member, rule)
      assert {:error, %Error{reason: :forbidden}} = Policy.unlock(member, rule)

      # An owner's change of a locked rule keeps the lock.
      assert {:ok, %Rule{locked: true, paths: ["/a"]}} =
               Policy.allow(scope, nil, %{host: "api.example", paths: ["/a"]})

      assert {:ok, %Rule{locked: false}} = Policy.unlock(scope, rule)
      assert {:ok, %Rule{}} = Policy.remove_rule(member, rule)
    end

    test "a locked rule's refusals say what is locked, then who may: the core's words, or an edition's sentence",
         %{scope: scope} do
      %{scope: member} = member_fixture(scope)
      target = target_fixture(scope)
      {:ok, rule} = Policy.allow(scope, nil, %{host: "api.example", locked: true})

      refusals = fn ->
        assert {:error, %Error{reason: :forbidden, message: change}} =
                 Policy.deny(member, nil, %{host: "api.example"})

        assert {:error, %Error{reason: :forbidden, message: remove}} =
                 Policy.remove_rule(member, rule)

        assert {:error, %Error{reason: :locked, message: paths}} =
                 Policy.allow_path(member, target, "api.example", "/v1")

        assert {:error, %Error{reason: :forbidden, message: unlock}} = Policy.unlock(member, rule)
        %{change: change, remove: remove, paths: paths, unlock: unlock}
      end

      core = refusals.()
      locked = "The rule for api.example is locked."
      assert core.change == "#{locked} Only an owner changes or removes a locked rule."
      assert core.remove == core.change

      assert core.paths ==
               "The workspace's rule for api.example is locked, so a repository cannot change its paths. An owner changes it in the workspace."

      assert core.unlock == "Only an owner locks or unlocks a rule."

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.LockWorded)
      sentence = Apiary.EditionStubs.LockWorded.sentence()
      worded = refusals.()
      assert worded.change == "#{locked} #{sentence}"
      assert worded.remove == worded.change

      assert worded.paths ==
               "The workspace's rule for api.example is locked, so a repository cannot change its paths. #{sentence}"

      # Lock and Unlock say who may and nothing before it: the edition's sentence alone.
      assert worded.unlock == sentence
      assert {:ok, %Rule{locked: true}} = Policy.get_rule(scope, rule.id)
    end

    test "the mode is an owner's or an admin's to change, in both directions", %{scope: scope} do
      %{scope: member} = member_fixture(scope)

      assert {:error, %Error{reason: :forbidden, message: message}} =
               Policy.set_mode(member, "enforce")

      assert message =~ "Only an owner or an admin changes the mode"
      assert Policy.get_mode(scope) == "observe"

      assert {:ok, "enforce"} = Policy.set_mode(scope, "enforce")
      assert {:error, %Error{reason: :forbidden}} = Policy.set_mode(member, "observe")
      assert Policy.get_mode(scope) == "enforce"
    end

    test "a lock is said as true or false: nothing a cast would read as true gets past", %{
      scope: scope
    } do
      %{scope: member} = member_fixture(scope)
      target = target_fixture(scope)

      for locked <- ["1", 1, "true", true, "t", "yes"] do
        assert {:error, %Error{reason: reason}} =
                 Policy.allow(member, nil, %{"host" => "api.example", "locked" => locked})

        assert reason in [:forbidden, :invalid], inspect(locked)

        # On a target it is a refusal with a sentence, never the database's constraint.
        for who <- [member, scope] do
          assert {:error, %Error{reason: :invalid}} =
                   Policy.allow(who, target, %{host: "api.example", locked: locked})
        end
      end

      assert [] = Policy.list_rules(scope, nil)
      assert [] = Policy.list_rules(scope, target)

      # An owner locks with true or "true"; "1" is refused for an owner too.
      assert {:error, %Error{reason: :invalid}} =
               Policy.allow(scope, nil, %{host: "a.example", locked: "1"})

      assert {:ok, %Rule{locked: true}} =
               Policy.allow(scope, nil, %{host: "a.example", locked: "true"})

      assert {:ok, %Rule{locked: false}} =
               Policy.allow(member, target, %{host: "b.example", locked: "false"})

      # And a member cannot unlock by any spelling.
      for locked <- [false, "false", "0", 0] do
        assert {:error, %Error{}} =
                 Policy.allow(member, nil, %{host: "a.example", locked: locked})
      end

      assert [%Rule{locked: true}] = Policy.list_rules(scope, nil)
    end

    test "only a rule of the workspace locks", %{scope: scope} do
      target = target_fixture(scope)

      assert {:error, %Error{reason: :invalid}} =
               Policy.allow(scope, target, %{host: "api.example", locked: true})

      {:ok, rule} = Policy.allow(scope, target, %{host: "api.example"})
      assert {:error, %Error{reason: :invalid}} = Policy.lock(scope, rule)
    end

    test "someone whose membership is gone changes nothing", %{scope: scope} do
      %{scope: member, membership: membership} = member_fixture(scope)
      {:ok, _} = Apiary.Organisations.remove_member(scope, membership.id)

      assert {:error, %Error{reason: :forbidden}} =
               Policy.allow(member, nil, %{host: "api.example"})

      assert {:error, %Error{reason: :forbidden}} = Policy.set_mode(member, "enforce")
    end

    test "an owner who is no longer a member hears so, on the mode and on a lock", %{
      scope: scope
    } do
      %{scope: gone, membership: membership} = member_fixture(scope, :owner)
      {:ok, rule} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _} = Apiary.Organisations.remove_member(scope, membership.id)

      for refused <- [Policy.set_mode(gone, "enforce"), Policy.lock(gone, rule)] do
        assert {:error, %Error{reason: :forbidden, message: message}} = refused
        assert message =~ "Only a member of this workspace"
      end
    end

    test "a write reads the caller's membership once, after the workspace's lock", %{
      scope: scope
    } do
      handler = "membership-reads-#{System.unique_integer()}"
      parent = self()

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == parent, do: send(parent, {:query, query})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, rule} = Policy.allow(scope, nil, %{host: "rule.example"})
      flush_queries()

      writes = [
        allow: fn -> Policy.allow(scope, nil, %{host: "api.example", locked: true}) end,
        lock: fn -> Policy.lock(scope, rule) end,
        set_mode: fn -> Policy.set_mode(scope, "enforce") end,
        allow_path: fn -> Policy.allow_path(scope, nil, "paths.example", "/a") end,
        remove_rule: fn -> Policy.remove_rule(scope, rule) end
      ]

      for {name, write} <- writes do
        assert {:ok, _value} = write.(), "#{name} was refused"
        queries = flush_queries()

        locked =
          Enum.find_index(queries, &(&1 =~ ~s("workspaces") and &1 =~ "FOR NO KEY UPDATE"))

        reads = for {query, i} <- Enum.with_index(queries), query =~ "memberships", do: {query, i}

        assert locked, "#{name} took no lock on the workspace"
        assert [{read, at}] = reads, "#{name} read memberships #{length(reads)} times"
        assert read =~ "FOR SHARE", "#{name} read the membership without FOR SHARE"
        assert at > locked, "#{name} read the membership before the workspace's lock"
      end
    end
  end

  defp flush_queries(acc \\ []) do
    receive do
      {:query, query} -> flush_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "isolation" do
    test "another workspace's target, rule, configuration and change are not found", %{
      scope: scope
    } do
      %{scope: other} = sign_up_fixture()
      target = target_fixture(other)
      {:ok, rule} = Policy.allow(other, target, %{host: "api.example"})
      {:ok, configuration} = Policy.current_configuration(other, target)
      %{items: [change]} = Policy.list_changes(other, target)

      assert {:error, %Error{reason: :not_found}} = Policy.get_target(scope, target.id)

      assert {:error, %Error{reason: :not_found}} =
               Policy.allow(scope, target, %{host: "b.example"})

      assert {:error, %Error{reason: :not_found}} = Policy.get_rule(scope, rule.id)
      assert {:error, %Error{reason: :not_found}} = Policy.remove_rule(scope, rule)
      assert {:error, %Error{reason: :not_found}} = Policy.lock(scope, rule.id)

      assert {:error, %Error{reason: :not_found}} =
               Policy.current_configuration(scope, target)

      assert {:error, %Error{reason: :not_found}} =
               Policy.configuration_for_digest(scope, nil, configuration.digest)

      assert {:error, %Error{reason: :not_found}} = Policy.get_change(scope, change.id)
      assert [] = Policy.list_rules(scope, target)
      assert %{items: []} = Policy.list_changes(scope, target)
      assert %{items: [%{action: "first_version"}]} = Policy.list_changes(scope, :all)
      assert [] = Policy.list_targets(scope)
      assert [] = Policy.suggestions(scope, target)
      assert Policy.effective(scope, target).allow == []

      # And the other workspace's policy is untouched by this one's.
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "mine.example"})
      assert Policy.effective(other, target).allow == ["api.example"]
    end

    test "the digests of another workspace's run are a refusal, not a raise", %{scope: scope} do
      %{scope: other} = sign_up_fixture()
      run = run_fixture(other)

      assert {:error, %Error{reason: :not_found}} = Policy.digests(scope, run)
      assert %{drift: false} = Policy.digests(other, run)
    end

    test "the database refuses a rule that names another workspace's target", %{scope: scope} do
      %{scope: other} = sign_up_fixture()
      target = target_fixture(other)

      assert_raise Ecto.ConstraintError, ~r/policy_rules_target_id_fkey/, fn ->
        Repo.insert!(%Rule{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          target_id: target.id,
          kind: "host",
          action: "allow",
          host: "api.example"
        })
      end
    end
  end

  describe "an address" do
    @address "An address is four numbers from 0 to 255 with dots between them and no leading zeros, such as 10.0.0.12."

    # A rule stored before the grammar refused its host: inserted as it is, past the changeset.
    defp stored_rule(scope, target, action, host) do
      Repo.insert!(%Rule{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        target_id: target && target.id,
        kind: "host",
        action: action,
        host: host
      })
    end

    test "is taken only as a.b.c.d; another form is refused with its own sentence",
         %{scope: scope} do
      assert {:ok, %Rule{host: "10.0.0.12"}} = Policy.allow(scope, nil, %{host: "10.0.0.12"})

      for host <- ~w(127.1 2130706433 0x7f.0.0.1 010.0.0.1 10.0.0.256 *.0.0.1 example.123) do
        assert {:error, %Error{reason: :invalid, field: :host, message: @address}} =
                 Policy.allow(scope, nil, %{host: host}),
               host
      end

      # Another bad host keeps its sentence.
      assert {:error, %Error{field: :host, message: "A host is a lower-case name" <> _}} =
               Policy.deny(scope, nil, %{host: "api.example:443"})

      # The changeset itself says it, in the errors domain.
      changeset = Rule.changeset(%Rule{}, %{action: "allow", host: "127.1"})
      assert %{host: [@address]} = errors_on(changeset)

      assert [%Rule{host: "10.0.0.12"}] = Policy.list_rules(scope, nil)
    end

    test "a connection to an address in another form makes no rule", %{scope: scope} do
      run =
        started_run(scope, shop(),
          egress: [%{"host" => "127.1"}, %{"host" => "0x7f.0.0.1"}, %{"host" => "10.0.0.12"}]
        )

      connections = Repo.all(from c in Connection, where: c.run_id == ^run.id)

      for host <- ["127.1", "0x7f.0.0.1"], level <- [:target, :workspace] do
        connection = Enum.find(connections, &(&1.host == host))

        assert {:error, %Error{reason: :invalid, field: :host, message: message}} =
                 Policy.rule_from_connection(scope, connection, :allow, level)

        assert message ==
                 "This host cannot be named in a policy: a rule takes a host name, not an address of this form."
      end

      assert {:ok, %Rule{host: "10.0.0.12"}} =
               Policy.rule_from_connection(
                 scope,
                 Enum.find(connections, &(&1.host == "10.0.0.12")),
                 :deny,
                 :workspace
               )
    end

    test "a rule stored in another form is left out of every document, which the schema accepts",
         %{scope: scope} do
      target = target_fixture(scope)
      {:ok, _} = Policy.set_mode(scope, "enforce")
      stored = stored_rule(scope, nil, "allow", "127.1")
      stored_deny = stored_rule(scope, nil, "deny", "*.0.0.1")
      stored_target = stored_rule(scope, target, "allow", "2130706433")

      # A change renders every holder: the stored rules are in none of them.
      {:ok, _} = Policy.allow(scope, nil, %{host: "10.0.0.1"})
      {:ok, _} = Policy.allow(scope, target, %{host: "api.example"})

      assert policy(current!(scope, nil))["egress"] == %{
               "mode" => "enforce",
               "allow" => ["10.0.0.1"],
               "allow_first" => ["api.anthropic.com"]
             }

      assert policy(current!(scope, target))["egress"] == %{
               "mode" => "enforce",
               "allow" => ["10.0.0.1", "api.example"],
               "allow_first" => ["api.anthropic.com"]
             }

      for configuration <- Repo.all(RunConfiguration) do
        assert :ok = Schema.validate(configuration.document)
        refute configuration.document =~ "127.1"
        refute configuration.document =~ "*.0.0.1"
        refute configuration.document =~ "2130706433"
      end

      # Not in force, and said why; nothing is deleted.
      entries = Map.new(Policy.effective(scope, target).entries, &{&1.rule.id, &1})

      for rule <- [stored, stored_deny, stored_target] do
        assert %{in_force: false, reason: :out_of_grammar, overridden_by: nil} =
                 entries[rule.id]
      end

      assert %{in_force: true} =
               Enum.find_value(entries, fn {_, e} -> e.host == "10.0.0.1" && e end)

      assert length(Policy.list_rules(scope, nil)) == 3

      # A render again, as after an upgrade, writes the same bytes.
      before = current!(scope, nil)
      assert {:ok, _} = Policy.rerender(scope.workspace.id)
      assert current!(scope, nil).digest == before.digest

      # Removed like any rule.
      assert {:ok, _} = Policy.remove_rule(scope, stored.id)
      assert length(Policy.list_rules(scope, nil)) == 2
    end

    @tag :capture_log
    test "a rendered document is refused when a host in it is out of the grammar" do
      document = fn egress ->
        Jason.encode!(%{
          "version" => 1,
          "security_policy" => %{
            "version" => 1,
            "egress" => Map.merge(%{"mode" => "enforce", "allow" => ["api.example"]}, egress)
          }
        })
      end

      assert :ok = Policy.valid_document(document.(%{}))
      assert :ok = Schema.validate(document.(%{"allow" => ["127.1"]}))

      for egress <- [
            %{"allow" => ["api.example", "127.1"]},
            %{"deny" => ["127.1"]},
            %{"paths" => %{"127.1" => ["/v1/*"]}}
          ] do
        assert {:error, %Error{reason: :invalid_document}} =
                 Policy.valid_document(document.(egress)),
               inspect(egress)
      end
    end
  end

  describe "every stored document" do
    test "is valid under the contract's schema, and its digest is of its bytes", %{scope: scope} do
      target = target_fixture(scope)
      {:ok, _} = Policy.set_mode(scope, "enforce")
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.example", locked: true})
      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/acme/shop.git/*"]})

      {:ok, _} = Policy.deny(scope, nil, %{host: "tracker.example"})
      {:ok, _} = Policy.allow(scope, target, %{host: "mcp.test"})
      {:ok, _} = Policy.deny(scope, target, %{host: "git.example"})
      {:ok, _} = Policy.allow(scope, target, %{host: "api.example", paths: ["/v1/*"]})

      configurations = Repo.all(RunConfiguration)
      assert length(configurations) >= 6

      for configuration <- configurations do
        assert :ok = Schema.validate(configuration.document)

        assert configuration.digest ==
                 "sha256=" <>
                   Base.encode16(:crypto.hash(:sha256, configuration.document), case: :lower)
      end
    end
  end

  describe "paths from a row" do
    setup %{scope: scope} do
      run =
        started_run(scope, shop(),
          egress: [
            %{"host" => "git.example", "path" => "/acme/shop.git/git-receive-pack"},
            %{"host" => "new.example"}
          ]
        )

      connections = Repo.all(from c in Connection, where: c.run_id == ^run.id)
      target = Repo.get!(Target, run.target_id)

      %{
        target: target,
        git: Enum.find(connections, &(&1.host == "git.example")),
        new: Enum.find(connections, &(&1.host == "new.example"))
      }
    end

    test "a host is allowed or denied in the target or in the workspace", ctx do
      assert {:ok, %Rule{host: "new.example", action: "allow", target_id: target_id}} =
               Policy.rule_from_connection(ctx.scope, ctx.new, :allow, :target)

      assert target_id == ctx.target.id

      assert {:ok, %Rule{host: "new.example", action: "deny", target_id: nil}} =
               Policy.rule_from_connection(ctx.scope, ctx.new, :deny, :workspace)
    end

    test "a harness fetch makes no rule at either level", ctx do
      run =
        started_run(ctx.scope, shop(),
          egress: [%{"host" => "fetch.example", "channel" => "stack"}]
        )

      fetch = Repo.one!(from c in Connection, where: c.run_id == ^run.id)
      assert fetch.channel == "stack"

      for action <- [:allow, :deny], level <- [:target, :workspace] do
        assert {:error, %Error{reason: :invalid, field: :host, message: message}} =
                 Policy.rule_from_connection(ctx.scope, fetch, action, level)

        assert message ==
                 "No rule can be made from a harness fetch: the stack proxy that sent it reads no rule of the workspace or of a repository."
      end

      refute Repo.exists?(from r in Rule, where: r.host == "fetch.example")
    end

    test "on a host held to paths the path is added or taken out", ctx do
      {:ok, _} =
        Policy.allow(ctx.scope, nil, %{host: "git.example", paths: ["/acme/shop.git/info/refs"]})

      assert {:ok, %Rule{target_id: target_id, paths: paths}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :allow, :target)

      assert target_id == ctx.target.id
      assert paths == ["/acme/shop.git/info/refs", "/acme/shop.git/git-receive-pack"]

      assert {:ok, %Rule{paths: ["/acme/shop.git/info/refs"]}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :deny, :target)

      assert {:error, %Error{message: message}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :deny, :target)

      assert message =~ "denied already"
    end

    test "a host row's rule is on every path, whatever paths the host is held to", ctx do
      {:ok, _} = Policy.allow(ctx.scope, nil, %{host: "git.example", paths: ["/acme/*"]})

      assert {:ok, %Rule{host: "git.example", action: "allow", paths: nil, target_id: nil}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :allow, :workspace, nil)

      assert {:ok, %Rule{host: "git.example", action: "deny", target_id: target_id}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :deny, :target, nil)

      assert target_id == ctx.target.id
    end

    test "a pattern's rule path is added to the host's paths, or taken out of them", ctx do
      assert {:ok, %Rule{host: "git.example", action: "allow", paths: ["/acme/*"]}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :allow, :workspace, "/acme/*")

      assert {:ok, %Rule{paths: ["/acme/*", "/acme/shop.git/info/refs"]}} =
               Policy.rule_from_connection(
                 ctx.scope,
                 ctx.git,
                 :allow,
                 :workspace,
                 "/acme/shop.git/info/refs"
               )

      assert {:ok, %Rule{paths: ["/acme/shop.git/info/refs"]}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :deny, :workspace, "/acme/*")

      # A host reached on every path keeps every path: no path rule can take one out.
      {:ok, _} = Policy.allow(ctx.scope, nil, %{host: "new.example"})

      assert {:error, %Error{field: :paths, message: message}} =
               Policy.rule_from_connection(ctx.scope, ctx.new, :deny, :workspace, "/v1/*")

      assert message =~ "every path but one"

      assert {:error, %Error{field: :paths}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :allow, :workspace, "/a*b")
    end

    test "allowing a connection that names no path, on a host held to paths, is refused", ctx do
      {:ok, _} = Policy.allow(ctx.scope, nil, %{host: "new.example", paths: ["/v1/*"]})

      for level <- [:target, :workspace] do
        assert {:error, %Error{reason: :invalid, field: :paths, message: message}} =
                 Policy.rule_from_connection(ctx.scope, ctx.new, :allow, level)

        assert message =~ "names no path"
      end

      assert [%Rule{paths: ["/v1/*"]}] = Policy.list_rules(ctx.scope, nil)
      assert [] = Policy.list_rules(ctx.scope, ctx.target)

      # Denying the host whole is still one click.
      assert {:ok, %Rule{action: "deny"}} =
               Policy.rule_from_connection(ctx.scope, ctx.new, :deny, :target)
    end

    test "a path cannot be taken out of every path or out of a pattern; a locked rule holds",
         ctx do
      {:ok, rule} = Policy.allow(ctx.scope, nil, %{host: "git.example"})

      assert {:error, %Error{message: message}} =
               Policy.deny_path(ctx.scope, nil, "git.example", "/x")

      assert message =~ "every path but one"

      {:ok, _} = Policy.allow(ctx.scope, nil, %{host: "git.example", paths: ["/acme/*"]})

      assert {:error, %Error{message: message}} =
               Policy.deny_path(ctx.scope, nil, "git.example", "/acme/shop")

      assert message =~ "pattern /acme/*"

      {:ok, _} = Policy.lock(ctx.scope, rule)

      assert {:error, %Error{reason: :locked}} =
               Policy.rule_from_connection(ctx.scope, ctx.git, :allow, :target)
    end

    test "another workspace's connection is not found; a run without a target goes to the workspace",
         ctx do
      %{scope: other} = sign_up_fixture()

      assert {:error, %Error{reason: :not_found}} =
               Policy.rule_from_connection(other, ctx.new, :allow, :workspace)

      run = started_run(ctx.scope, %{}, egress: [%{"host" => "new.example"}])
      connection = Repo.one!(from c in Connection, where: c.run_id == ^run.id)

      assert {:error, %Error{reason: :not_found, message: message}} =
               Policy.rule_from_connection(ctx.scope, connection, :allow, :target)

      assert message =~ "names no repository"

      assert {:ok, %Rule{}} =
               Policy.rule_from_connection(ctx.scope, connection, :allow, :workspace)
    end

    test "a host cut for being longer than 255 bytes makes no rule", ctx do
      # Cut to its first 255 bytes it would read as a host name; cut and marked it does not.
      long = String.duplicate("abcdefgh.", 33) <> "example"

      run =
        started_run(ctx.scope, shop(),
          egress: [%{"host" => long, "decision" => "denied", "rule" => ""}]
        )

      connection = Repo.one!(from c in Connection, where: c.run_id == ^run.id)
      assert String.ends_with?(connection.host, "…")
      rules = {Policy.list_rules(ctx.scope, nil), Policy.list_rules(ctx.scope, ctx.target)}

      for action <- [:allow, :deny], level <- [:target, :workspace] do
        assert {:error, %Error{reason: :invalid, field: :host}} =
                 Policy.rule_from_connection(ctx.scope, connection, action, level)
      end

      assert {Policy.list_rules(ctx.scope, nil), Policy.list_rules(ctx.scope, ctx.target)} ==
               rules
    end
  end

  describe "suggestions" do
    test "the harness's hosts the policy does not cover, bounded and in the grammar", %{
      scope: scope
    } do
      run = started_run(scope, shop())
      target = Repo.get!(Target, run.target_id)

      event_fixture(run, 10, "run.policy_applied", %{
        "mode" => "enforce",
        "harness_hosts" => [
          "api.example",
          "docs.s.example",
          "registry.example",
          "NOT A HOST",
          "https://x.example",
          7
        ]
      })

      other = started_run(scope, shop())
      event_fixture(other, 10, "run.policy_applied", %{"harness_hosts" => ["registry.example"]})

      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})
      {:ok, _} = Policy.allow(scope, target, %{host: "*.s.example"})

      assert [%{host: "registry.example", runs: 2, last_seen_at: %DateTime{}}] =
               Policy.suggestions(scope, target)

      # Shown against the record and against the rules.
      started_run(scope, shop(),
        egress: [
          %{"host" => "registry.example", "decision" => "denied"},
          %{"host" => "registry.example", "decision" => "denied"},
          %{"host" => "api.example", "decision" => "allowed"}
        ]
      )

      assert [%{host: "registry.example", allowed: 0, denied: 2}] =
               Policy.suggestions(scope, target)

      # The stack proxy's attempts count for none: the rules do not decide them.
      started_run(scope, shop(),
        egress: [
          %{"host" => "registry.example", "decision" => "allowed", "channel" => "stack"},
          %{"host" => "registry.example", "decision" => "denied", "channel" => "stack"}
        ]
      )

      assert [%{host: "registry.example", allowed: 0, denied: 2}] =
               Policy.suggestions(scope, target)

      future = DateTime.add(DateTime.utc_now(), 60, :second)
      assert [%{allowed: 0, denied: 0}] = Policy.suggestions(scope, target, future)

      workspace_rule = Enum.find(Policy.list_rules(scope, nil), &(&1.host == "api.example"))

      assert %{
               suggested: [%{host: "registry.example", denied: 2}],
               covered: [
                 %{host: "api.example", by: "api.example", source: :workspace, rule_id: rule_id},
                 %{host: "docs.s.example", by: "*.s.example", source: :target}
               ]
             } = Policy.declared_hosts(scope, target)

      assert rule_id == workspace_rule.id

      %{scope: other} = sign_up_fixture()
      assert %{suggested: [], covered: []} = Policy.declared_hosts(other, target)

      # A host somebody denied is not suggested; one allowed is covered.
      {:ok, _} = Policy.deny(scope, nil, %{host: "registry.example"})
      assert [] = Policy.suggestions(scope, target)
      {:ok, _} = Policy.allow(scope, target, %{host: "registry.example"})
      assert [] = Policy.suggestions(scope, target)
    end
  end

  describe "export" do
    test "hosts alone are the Forager file's egress section", %{scope: scope} do
      {:ok, _} = Policy.set_mode(scope, "enforce")
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.example"})
      {:ok, _} = Policy.allow(scope, nil, %{host: "api.example"})

      assert {:ok, %{forager_file: forager_file, policy_file: nil, notes: []}} =
               Policy.export(scope, nil)

      assert forager_file == """
             # ~/.config/qory/forager.yaml
             gateway:
               egress:
                 mode: enforce
                 allow:
                   - "api.anthropic.com"
                   - "api.example"
                   - "*.example"
             """
    end

    test "a deny is in the egress section and in the policy file, and observe's note says so",
         %{scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "*.example"})
      {:ok, _} = Policy.deny(scope, nil, %{host: "tracker.example"})
      {:ok, _} = Policy.deny(scope, nil, %{host: "*.ads.example"})

      assert {:ok, %{forager_file: forager_file, policy_file: nil, notes: [note]}} =
               Policy.export(scope, nil)

      assert forager_file == """
             # ~/.config/qory/forager.yaml
             gateway:
               egress:
                 mode: observe
                 allow:
                   - "api.anthropic.com"
                   - "*.example"
                 deny:
                   - "tracker.example"
                   - "*.ads.example"
             """

      assert note =~ "only a host in deny is denied"

      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/a/*"]})
      assert {:ok, %{policy_file: policy_file}} = Policy.export(scope, nil)

      assert policy_file =~ """
             egress:
               mode: observe
               allow:
                 - "api.anthropic.com"
                 - "git.example"
                 - "*.example"
               deny:
                 - "tracker.example"
                 - "*.ads.example"
               paths:
             """
    end

    test "what YAML reads as a line break is refused in a rule, and escaped should it be there",
         %{scope: scope} do
      assert {:error, %Error{field: :paths}} =
               Policy.allow(scope, nil, %{host: "git.example", paths: ["/a\u2028b"]})

      # The export does not lean on that: a scalar is one line whatever it holds.
      effective = %Apiary.Policy.Effective{
        mode: "enforce",
        allow: ["git.example"],
        paths: %{"git.example" => ["/a\u2028b", "/c\u2029d", "/e\u0085f", "/ü/🐝"]}
      }

      %{policy_file: policy_file} = Apiary.Policy.Export.text(effective)

      refute policy_file =~ ~r/[\x{85}\x{2028}\x{2029}]/u
      assert policy_file =~ ~S("/a\u2028b")
      assert policy_file =~ ~S("/c\u2029d")
      assert policy_file =~ ~S("/e\u0085f")
      # Nothing else is escaped: an astral character stays itself.
      assert policy_file =~ ~s("/ü/🐝")
    end

    test "paths go to a policy file", %{scope: scope} do
      {:ok, _} = Policy.allow(scope, nil, %{host: "git.example", paths: ["/acme/shop.git/*"]})

      assert {:ok, %{forager_file: forager_file, policy_file: policy_file, notes: [_ | _]}} =
               Policy.export(scope, nil)

      refute forager_file =~ "paths"

      assert policy_file == """
             # A file outside the checkout, given with: qory run --policy <file>
             version: 1
             egress:
               mode: observe
               allow:
                 - "api.anthropic.com"
                 - "git.example"
               paths:
                 "git.example":
                   - "/acme/shop.git/*"
             """
    end
  end
end

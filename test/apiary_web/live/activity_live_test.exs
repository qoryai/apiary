defmodule ApiaryWeb.ActivityLiveTest do
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures
  import Apiary.NodesFixtures, only: [node_fixture: 1, pool_fixture: 2, gateway_fixture: 2]
  import Apiary.OrganisationsFixtures

  alias Apiary.{Audit, Organisations, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Organisations.{Membership, Workspace}

  defp open(conn, scope, query \\ "") do
    {:ok, view, _html} = live(conn, "/#{scope.organisation.slug}/audit-log#{query}")
    render_async(view)
    view
  end

  defp entries(scope, filters \\ %{}) do
    {:ok, %{entries: entries}} = Audit.list_entries(scope, filters)
    entries
  end

  defp text(view, selector),
    do: view |> element(selector) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

  # The Action filter's options, as `{value, words}`, in the order it shows them.
  defp action_options(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#filter-action-form li")
    |> Enum.map(fn li ->
      [value] = li |> LazyHTML.query("input") |> LazyHTML.attribute("value")
      {value, li |> LazyHTML.text() |> String.trim()}
    end)
  end

  # The ids of the rows, in the order the table shows them.
  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#activity tr[id]")
    |> LazyHTML.attribute("id")
  end

  describe "as an owner" do
    setup :register_and_log_in_user

    @tag needs: :secrets
    test "names a stored secret and a variable by name, never by value",
         %{conn: conn, scope: scope} do
      {:ok, secret} =
        Apiary.Secrets.create_secret(scope, %{
          name: "GITHUB_APP_PRIVATE_KEY",
          value: "s3cr3t-value"
        })

      {:ok, _secret} = Apiary.Secrets.rename_value(scope, secret, nil, "main-app")

      {:ok, _variable} =
        Apiary.Variables.create_variable(scope, :workspace, %{name: "NODE_ENV", value: "plain"})

      view = open(conn, scope)
      [variable, renamed, created | _older] = entries(scope)

      assert text(view, "#entry-#{created.id}-action") =~ "Created a stored secret"
      assert text(view, "#entry-#{created.id}-subject") =~ "GITHUB_APP_PRIVATE_KEY"
      assert text(view, "#entry-#{renamed.id}-action") =~ "Renamed a value ID of a stored secret"
      assert text(view, "#entry-#{variable.id}-action") =~ "Set a variable"
      assert text(view, "#entry-#{variable.id}-subject") =~ "NODE_ENV"
      refute render(view) =~ "s3cr3t-value"
    end

    test "lists the organisation's changes, newest first", %{conn: conn, scope: scope} do
      node = node_fixture(scope)
      {:ok, _workspace} = Organisations.update_workspace(scope, %{name: "Production"})
      %{access_key: key} = node_key_fixture(scope, node, %{label: "build-01"})

      view = open(conn, scope)
      [created, renamed | _older] = entries(scope)

      assert row_ids(view) |> Enum.take(2) == ["entry-#{created.id}", "entry-#{renamed.id}"]

      assert text(view, "#entry-#{created.id}-action") =~ "Added an access key to a machine"
      assert text(view, "#entry-#{created.id}-subject") =~ "build-01"
      assert text(view, "#entry-#{created.id}-change") =~ key.key_id
      assert text(view, "#entry-#{renamed.id}-action") =~ "Renamed the workspace"
      assert text(view, "#entry-#{renamed.id}-change") =~ "Main → Production"
      assert text(view, "#entry-#{renamed.id}-actor") =~ scope.user.email
      assert has_element?(view, "#entry-#{renamed.id}-time[datetime][title]")
      # A page of the organisation's sidebar, its entry current, not a section of the
      # settings: no second column, and the sidebar's Settings is not current.
      assert has_element?(view, "aside#sidebar[aria-label='Organisation']")
      assert has_element?(view, "#nav-audit_log[aria-current='page']")
      assert has_element?(view, "#nav-audit_log[href='/#{scope.organisation.slug}/audit-log']")
      assert has_element?(view, "h1#page-header-title", "Audit log")
      refute has_element?(view, "#settings-tabs")
      refute has_element?(view, "#nav-organisation[aria-current='page']")
      refute has_element?(view, "#nav-activity")
    end

    test "fits a phone: Who shows from 600 px of the table, and a cut word keeps the whole of it in its title",
         %{conn: conn, scope: scope} do
      node = node_fixture(scope)
      {:ok, _workspace} = Organisations.update_workspace(scope, %{name: "Production"})
      %{access_key: _key} = node_key_fixture(scope, node, %{label: "build-01"})

      view = open(conn, scope)
      [created, renamed | _older] = entries(scope)

      head = "[role=region][aria-label='Audit log'] thead"
      assert has_element?(view, "#{head} th.q-from-sm", "Who")
      refute has_element?(view, "#{head} th.q-from-sm", "Subject")
      assert has_element?(view, "td.q-from-sm > #entry-#{renamed.id}-actor")

      # The person's name, cut to its column.
      email = scope.user.email
      assert has_element?(view, "#entry-#{renamed.id}-actor > .q-cut[title='#{email}']", email)

      # What breaks between its words; the subject, then where it happened, each cut with
      # the whole of it in its title, the subject giving way first.
      assert has_element?(view, "#entry-#{created.id}-action.q-parts")
      assert has_element?(view, "#entry-#{created.id}-subject > .q-cut[title='build-01']")

      assert has_element?(
               view,
               "#entry-#{created.id}-subject > [class~='shrink-[1000]'][title='build-01']"
             )

      assert has_element?(
               view,
               "#entry-#{created.id}-subject > .q-faint.q-cut.shrink[title='in Production']",
               "in Production"
             )

      refute has_element?(view, "#entry-#{created.id}-subject .truncate")
      # It gives way down to a floor of five letters, never a fixed width.
      refute has_element?(view, "#entry-#{created.id}-subject > .shrink-0")
      assert has_element?(view, "#entry-#{created.id}-subject > [class~='min-w-[5ch]']")

      # Each line of the change breaks between its parts.
      assert has_element?(view, "#entry-#{renamed.id}-change > span.q-parts", "Production")
      refute has_element?(view, "#entry-#{renamed.id}-change > span:not(.q-parts)")
    end

    @tag needs: [:factory, :secrets]
    test "a moved model provider key shows its identity line", %{conn: conn, scope: scope} do
      _storefront = workspace_fixture(scope.organisation, "Storefront")
      key = %{"provider" => "anthropic", "value" => "sk-ant-activity-0123456789abcdef"}
      {:ok, every, "key-1"} = Apiary.Connections.add_key(scope, Map.put(key, "applies_to", "all"))

      {:ok, _every, "key-2"} =
        Apiary.Connections.add_key(scope, Map.put(key, "applies_to", "all"))

      {:ok, _moved_to, "key-2"} =
        Apiary.Connections.update_provider_key(scope, every, "key-2", %{
          "value_id" => "key-2",
          "applies_to" => "selected",
          "workspace_ids" => [scope.workspace.id]
        })

      [moved] =
        Repo.all(
          from e in Audit.Entry,
            where: fragment("?->>'change'", e.details) == "provider_key_moved"
        )

      view = open(conn, scope)
      assert text(view, "#entry-#{moved.id}-action") =~ "Moved a model provider key"
      assert moved.details["identity"] =~ "…cdef"
      assert text(view, "#entry-#{moved.id}-change") =~ moved.details["identity"]
    end

    test "its title names the organisation", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      assert page_title(view) =~ "Audit log · #{scope.organisation.name}"
    end

    test "the breadcrumb ends with Audit log, the page itself", %{conn: conn, scope: scope} do
      view = open(conn, scope)

      assert crumbs(view, :organisation) == [{"Audit log", nil}]
      assert has_element?(view, "#breadcrumb [aria-current=page]", "Audit log")
    end

    test "the Action filter's box narrows its options, keeping the chosen one",
         %{conn: conn, scope: scope} do
      view = open(conn, scope, "?action=workspace.rename")
      every = action_options(view)

      assert has_element?(view, "#filter-action-search[aria-label='Find an action']")

      view
      |> form("#filter-action-narrow")
      |> render_change(%{"_filter" => "action", "q" => "ACCESS KEY"})

      narrowed = action_options(view)
      assert length(narrowed) < length(every)
      assert {"access_key.add", "Access key added"} in narrowed
      # The chosen action stays, so its chip still names it.
      assert List.keymember?(narrowed, "workspace.rename", 0)
      assert has_element?(view, "#filter-action-button", "Workspace renamed")

      for {value, words} <- narrowed, value != "workspace.rename" do
        assert String.downcase(words) =~ "access key"
      end

      view
      |> form("#filter-action-narrow")
      |> render_change(%{"_filter" => "action", "q" => ""})

      assert action_options(view) == every
    end

    test "its old paths send on to it, with the query", %{conn: conn, scope: scope} do
      for old <- ["activity", "settings/audit-log"] do
        conn = get(conn, "/#{scope.organisation.slug}/#{old}?action=access_key.create")

        assert redirected_to(conn, 302) ==
                 "/#{scope.organisation.slug}/audit-log?action=access_key.create"
      end
    end

    test "shows no other organisation's entries", %{conn: conn, scope: scope} do
      other = sign_up_fixture()
      {:ok, _workspace} = Organisations.update_workspace(other.scope, %{name: "Elsewhere"})
      [theirs | _] = entries(other.scope)

      view = open(conn, scope)
      refute has_element?(view, "#entry-#{theirs.id}")
      refute render(view) =~ "Elsewhere"
    end

    test "filters by action", %{conn: conn, scope: scope} do
      {:ok, _workspace} = Organisations.update_workspace(scope, %{name: "Production"})
      access_key_fixture(scope)
      [created] = entries(scope, %{action: "access_key.add"})
      [renamed] = entries(scope, %{action: "workspace.rename"})

      view = open(conn, scope)

      view
      |> form("#filter-action-form")
      |> render_change(%{"_filter" => "action", "action" => "access_key.add"})

      assert_patch(
        view,
        "/#{scope.organisation.slug}/audit-log?action=access_key.add"
      )

      render_async(view)
      assert row_ids(view) == ["entry-#{created.id}"]
      refute has_element?(view, "#entry-#{renamed.id}")

      view = open(conn, scope, "?action=no.such")
      assert has_element?(view, "#entry-#{renamed.id}")
    end

    @tag needs: :secrets
    test "Integration changed finds the entries of connection.write, provider.write and runtime.write",
         %{conn: conn, scope: scope} do
      {:ok, _runtime} = Apiary.Connections.create_runtime(scope, %{runtime: "claude"})
      {:ok, _service} = Apiary.Connections.create_service(scope, %{service: "sentry"})
      [runtime_entry] = entries(scope, %{action: "runtime.write"})
      service_entry = Enum.find(entries(scope), &(&1.action == "connection.write"))

      # The split actions have no option: the one option is as it was before the split.
      view = open(conn, scope)
      options = action_options(view)
      assert {"connection.write", "Integration changed"} in options
      assert Enum.count(options, &(elem(&1, 1) == "Integration changed")) == 1
      refute Enum.any?(options, &(elem(&1, 0) in ["provider.write", "runtime.write"]))

      view = open(conn, scope, "?action=connection.write")

      assert Enum.sort(row_ids(view)) ==
               Enum.sort(["entry-#{runtime_entry.id}", "entry-#{service_entry.id}"])

      assert text(view, "#entry-#{runtime_entry.id}-action") == "Added an integration"
    end

    test "no action in the filter is shown by its code name", %{conn: conn, scope: scope} do
      options =
        conn
        |> open(scope)
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#filter-action-form li")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

      assert options != []

      for option <- options do
        refute option =~ ~r/^[a-z_]+\.[a-z_]+$/, "#{option} is a code name"
      end

      assert "Owner made on Qory Apiary" in options
    end

    test "filters by workspace", %{conn: conn, scope: scope} do
      second =
        Repo.insert!(%Workspace{
          organisation_id: scope.organisation.id,
          name: "Second",
          slug: "second",
          domain: "software",
          type: "qory.software"
        })

      {:ok, in_second} =
        Audit.record(Repo, scope, :"workspace.rename", second, %{
          before: %{name: "Old"},
          after: %{name: "Second"}
        })

      {:ok, _workspace} = Organisations.update_workspace(scope, %{name: "Production"})
      [in_first] = entries(scope, %{action: "workspace.rename", workspace_id: scope.workspace.id})

      view = open(conn, scope, "?workspace_id=#{second.id}")
      assert row_ids(view) == ["entry-#{in_second.id}"]

      view
      |> form("#filter-workspace-form")
      |> render_change(%{"_filter" => "workspace_id", "workspace_id" => scope.workspace.id})

      assert_patch(
        view,
        "/#{scope.organisation.slug}/audit-log?workspace_id=#{scope.workspace.id}"
      )

      render_async(view)
      assert has_element?(view, "#entry-#{in_first.id}")
      refute has_element?(view, "#entry-#{in_second.id}")
    end

    test "pages fifty at a time", %{conn: conn, scope: scope} do
      no_policy_version!(scope.workspace)

      for n <- 1..55 do
        {:ok, _entry} =
          Audit.record(Repo, scope, :"workspace.rename", scope.workspace, %{
            before: %{name: "Name #{n}"},
            after: %{name: "Name #{n + 1}"}
          })
      end

      view = open(conn, scope)
      assert length(row_ids(view)) == 50
      refute has_element?(view, "#activity-newer")

      view |> element("#activity-older") |> render_click()
      assert_patch(view, "/#{scope.organisation.slug}/audit-log?page=2")
      render_async(view)

      # The 55 renames, the sign-up and the custom type of the Qory template.
      assert length(row_ids(view)) == 7
      assert has_element?(view, "#activity-newer")
      refute has_element?(view, "#activity-older")
    end

    test "a page past the last says so and leads back to the first", %{
      conn: conn,
      scope: scope
    } do
      no_policy_version!(scope.workspace)

      for page <- ["7", "99999999999999999999"] do
        view = open(conn, scope, "?page=#{page}")
        assert text(view, "#activity-past-end") =~ "The audit log has fewer pages than that."
        refute has_element?(view, "#activity-empty")

        view |> element("#activity-first-page") |> render_click()
        assert_patch(view, "/#{scope.organisation.slug}/audit-log")
        render_async(view)
        assert length(row_ids(view)) == 2
      end
    end

    test "names an access key and the instance as actors", %{conn: conn, scope: scope} do
      %{access_key: key} = access_key_fixture(scope, %{label: "build-01"})

      {:ok, by_key} =
        Audit.record(Repo, Scope.for_access_key(key), :"workspace.rename", scope.workspace, %{})

      Repo.insert_all("audit_entries", [
        %{
          id: Ecto.UUID.bingenerate(),
          organisation_id: Ecto.UUID.dump!(scope.organisation.id),
          actor_kind: "instance",
          action: "organisation.rename",
          subject_kind: "organisation",
          subject_id: Ecto.UUID.dump!(scope.organisation.id),
          inserted_at: ~N[2020-01-01 00:00:00]
        }
      ])

      {:ok, 1} = Audit.prune(Scope.for_instance(scope.organisation), days: 90)
      [pruned] = entries(scope, %{action: "audit.prune"})

      view = open(conn, scope)
      assert text(view, "#entry-#{by_key.id}-actor") =~ "build-01"
      assert text(view, "#entry-#{by_key.id}-actor") =~ key.key_id
      assert has_element?(view, "#entry-#{by_key.id}-actor > .q-cut[title='build-01']")
      assert text(view, "#entry-#{pruned.id}-actor") =~ "Qory Apiary"
      assert text(view, "#entry-#{pruned.id}-change") =~ "1 entry older than 90 days"
    end

    test "a person whose account is gone reads as a former member", %{conn: conn, scope: scope} do
      gone = %{scope | user: %{scope.user | id: Ecto.UUID.generate()}}
      {:ok, entry} = Audit.record(Repo, gone, :"workspace.rename", scope.workspace, %{})

      view = open(conn, scope)
      assert text(view, "#entry-#{entry.id}-actor") =~ "Former member"

      assert has_element?(
               view,
               "#entry-#{entry.id}-actor > .q-faint.q-cut[title='Former member']"
             )
    end

    test "a person who deleted their account reads as a former member, as actor and subject",
         %{conn: conn, scope: scope} do
      %{scope: member, user: user} = member_fixture(scope, :admin)
      %{access_key: key} = access_key_fixture(member, %{label: "theirs"})
      {:ok, _} = Apiary.Accounts.delete_user(member)
      [created] = entries(scope, %{action: "access_key.add"})
      [left] = entries(scope, %{action: "member.remove"})

      view = open(conn, scope)
      assert text(view, "#entry-#{created.id}-actor") =~ "Former member"
      refute render(view) =~ user.email
      assert text(view, "#entry-#{left.id}-actor") =~ "Former member"
      assert text(view, "#entry-#{left.id}-subject") =~ "Former member"

      assert text(view, "#entry-#{left.id}-action") =~
               "Deleted their account, which ended their membership"

      # The key they made stays with the workspace.
      assert text(view, "#entry-#{created.id}-subject") =~ key.label
    end

    test "a workspace's deletion, cancelling and purge name it, until it is purged",
         %{conn: conn, scope: scope} do
      workspace = workspace_fixture(scope.organisation, "Staging")
      {:ok, _} = Apiary.Deletion.delete_workspace(scope, workspace.id, "staging")
      [deleted] = entries(scope, %{action: "workspace.delete"})

      view = open(conn, scope)
      assert text(view, "#entry-#{deleted.id}-action") =~ "Deleted a workspace"
      assert text(view, "#entry-#{deleted.id}-subject") =~ "Staging"
      assert text(view, "#entry-#{deleted.id}-change") =~ "Purged on"

      Repo.update_all(from(w in Workspace, where: w.id == ^workspace.id),
        set: [purge_after: DateTime.add(DateTime.utc_now(), -60, :second)]
      )

      {:ok, :purged} =
        Apiary.Deletion.purge_workspace(Scope.for_instance(scope.organisation, workspace))

      [purged] = entries(scope, %{action: "workspace.purge"})

      view = open(conn, scope)
      assert text(view, "#entry-#{purged.id}-actor") =~ "Qory Apiary"
      assert text(view, "#entry-#{purged.id}-action") =~ "Purged a deleted workspace"
      assert text(view, "#entry-#{purged.id}-subject") =~ "A deleted workspace"
    end

    test "a member's level change names the member", %{conn: conn, scope: scope} do
      %{membership: membership, user: member} = member_fixture(scope, :member)
      {:ok, _} = Organisations.set_member_level(scope, membership.id, :owner)
      [changed] = entries(scope, %{action: "member.change_level"})

      view = open(conn, scope)
      assert text(view, "#entry-#{changed.id}-subject") =~ member.email
      assert text(view, "#entry-#{changed.id}-change") =~ "Member → Owner"
    end

    test "a member's suspension names the member", %{conn: conn, scope: scope} do
      %{membership: membership, user: member} = member_fixture(scope, :member)
      {:ok, _} = Organisations.suspend_member(scope, membership.id)
      [suspended] = entries(scope, %{action: "member.suspend"})

      view = open(conn, scope)
      assert text(view, "#entry-#{suspended.id}-action") =~ "Suspended a member"
      assert text(view, "#entry-#{suspended.id}-subject") =~ member.email
    end

    test "a person who removed themselves left; one removed by another was removed", %{
      conn: conn,
      scope: scope
    } do
      %{scope: leaving, membership: left} = member_fixture(scope, :member)
      %{membership: removed} = member_fixture(scope, :member)
      {:ok, _} = Organisations.remove_member(leaving, left.id)
      {:ok, _} = Organisations.remove_member(scope, removed.id)

      [by_owner, by_themselves] = entries(scope, %{action: "member.remove"})
      assert by_themselves.subject_id == left.id
      assert by_owner.subject_id == removed.id

      view = open(conn, scope)
      assert text(view, "#entry-#{by_themselves.id}-action") =~ "Left the organisation"
      assert text(view, "#entry-#{by_owner.id}-action") =~ "Removed a member"
    end

    @tag needs: :security
    test "shows a workspace's policy version 1", %{conn: conn, scope: scope} do
      assert conn |> open(scope) |> render() =~ "Version 1: observe, with no rules"
    end

    test "leaves out a workspace's policy version 1 where the policy is hidden", %{
      conn: conn,
      scope: scope
    } do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      :ok = Apiary.EditionStubs.HidesNamed.put([:security])

      refute conn |> open(scope) |> render() =~ "Version 1: observe, with no rules"
    end

    @tag needs: :security
    test "a policy change says the rule and the version", %{conn: conn, scope: scope} do
      {:ok, _rule} = Apiary.Policy.allow(scope, nil, %{host: "api.example"})
      [added, _first_version] = entries(scope, %{action: "security_policy.edit"})

      view = open(conn, scope)
      assert text(view, "#entry-#{added.id}-action") =~ "Added a policy rule"
      assert text(view, "#entry-#{added.id}-change") =~ "api.example"
      assert text(view, "#entry-#{added.id}-change") =~ "Now v2"
    end

    @tag needs: :security
    test "a feature hidden from the reader leaves the filter, and its entries still show", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _rule} = Apiary.Policy.allow(scope, nil, %{host: "api.example"})
      [added, _first_version] = entries(scope, %{action: "security_policy.edit"})

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      :ok = Apiary.EditionStubs.HidesNamed.put([:security, :secrets])
      view = open(conn, scope)

      values = Enum.map(action_options(view), &elem(&1, 0))
      assert "workspace.rename" in values

      for action <-
            ~w(security_policy.edit security_policy.set_mode secret.write variable.edit connection.write),
          do: refute(action in values, action)

      assert text(view, "#entry-#{added.id}-action") =~ "Added a policy rule"
    end

    test "the nodes hidden from the reader leave the filter, and their entries still show", %{
      conn: conn,
      scope: scope
    } do
      node = Apiary.NodesFixtures.node_fixture(scope, name: "build-01")
      [created] = entries(scope, %{action: "node.create"})

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      :ok = Apiary.EditionStubs.HidesNamed.put([:nodes])
      view = open(conn, scope)

      values = Enum.map(action_options(view), &elem(&1, 0))
      assert "workspace.rename" in values

      for action <-
            ~w(node.create node.edit node.delete node.clear_instance access_key.create_code access_key.cancel_code access_key.add access_key.revoke),
          do: refute(action in values, action)

      assert text(view, "#entry-#{created.id}-action") =~ "Created a machine"
      refute render(view) =~ "/machines/#{node.public_id}"

      # Shown again, the filter offers them.
      :ok = Apiary.EditionStubs.HidesNamed.put([])
      values = Enum.map(action_options(open(conn, scope)), &elem(&1, 0))
      assert "node.create" in values
      assert "access_key.revoke" in values
    end

    test "words a machine's, a pool's and a gateway's entries by the kind, and the filter by all three",
         %{conn: conn, scope: scope} do
      pool = pool_fixture(scope, name: "spot-runners")
      gateway = gateway_fixture(scope, name: "edge-01")
      %{access_key: _key} = node_key_fixture(scope, pool, %{label: "runners"})
      {:ok, _renamed} = Apiary.Nodes.update_node(scope, gateway, %{"name" => "edge-02"})
      machine = node_fixture(scope)
      node_key_fixture(scope, machine, %{label: "machine"})
      {:ok, _deleted} = Apiary.Nodes.delete_node(scope, machine)

      view = open(conn, scope)
      action = fn entry -> text(view, "#entry-#{entry.id}-action") end

      [pool_made] =
        entries(scope, %{action: "node.create"}) |> Enum.filter(&(&1.subject_id == pool.id))

      [gateway_made] =
        entries(scope, %{action: "node.create"}) |> Enum.filter(&(&1.subject_id == gateway.id))

      [_first_key, key_added] = entries(scope, %{action: "access_key.add"})
      [revoked] = entries(scope, %{action: "access_key.revoke"})
      [changed] = entries(scope, %{action: "node.edit"})
      [deleted] = entries(scope, %{action: "node.delete"})

      assert action.(pool_made) =~ "Created a pool"
      assert text(view, "#entry-#{pool_made.id}-change") == "Pool spot-runners"
      assert action.(gateway_made) =~ "Created a gateway"
      # The name the gateway was created with, edge-01, before its rename.
      assert text(view, "#entry-#{gateway_made.id}-change") == "Gateway edge-01"
      assert action.(key_added) =~ "Added an access key to a pool"
      assert action.(changed) =~ "Changed a gateway"
      assert action.(deleted) =~ "Deleted a machine"
      assert action.(revoked) =~ "Revoked an access key with its deleted machine"
      refute render(view) =~ "a node"

      options = Map.new(action_options(view))
      assert options["node.create"] =~ "Machine, pool or gateway created"
      assert options["node.edit"] =~ "Machine, pool or gateway changed"
      assert options["node.delete"] =~ "Machine, pool or gateway deleted"
    end

    test "a load that fails says so, and where the reason is", %{conn: conn, scope: scope} do
      view = open(conn, scope)

      {1, _} =
        Repo.update_all(
          from(m in Membership,
            where: m.user_id == ^scope.user.id and m.organisation_id == ^scope.organisation.id
          ),
          set: [level: :member]
        )

      view
      |> form("#filter-action-form")
      |> render_change(%{"_filter" => "action", "action" => "workspace.rename"})

      render_async(view)

      assert String.trim(text(view, "#activity-error")) ==
               "The audit log could not be loaded. Reload the page; if it keeps happening, " <>
                 "Qory Apiary's log has the reason."
    end

    test "says so when nothing matches", %{conn: conn, scope: scope} do
      view = open(conn, scope, "?action=node.clear_instance")
      assert has_element?(view, "#activity-empty", "No entries match these filters")
      assert has_element?(view, "#activity-filters-clear")
    end
  end

  describe "as a member" do
    setup %{conn: conn} do
      %{scope: owner} = sign_up_fixture()
      %{user: member} = member_fixture(owner, :member)
      %{conn: log_in_user(conn, member), owner: owner}
    end

    test "the page does not exist, and the navigation leaves it out", %{
      conn: conn,
      owner: owner
    } do
      assert_error_sent(:not_found, fn ->
        get(conn, "/#{owner.organisation.slug}/audit-log")
      end)

      {:ok, view, _html} = live(conn, ~p"/#{owner.organisation}/settings/people")
      refute has_element?(view, "#nav-audit_log")
      refute has_element?(view, "#settings-tab-audit_log")
    end
  end
end

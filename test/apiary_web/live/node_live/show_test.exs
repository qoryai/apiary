defmodule ApiaryWeb.NodeLive.ShowTest do
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunListFixtures, only: [queue_run!: 3]

  alias Apiary.Nodes
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.Runs.{Run, SessionRecord}

  defp node_path(scope, node, rest \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/machines/#{node}" <> rest

  defp member_conn(scope, level \\ :member) do
    %{user: user} = member_fixture(scope, level)
    log_in_user(build_conn(), user)
  end

  setup :register_and_log_in_user

  # A fragment without its ids and the values its controls send, which keep what Forager
  # sent as it was sent.
  defp strip_ids(html), do: String.replace(html, ~r/ (id|phx-value-[a-z]+|href)="[^"]*"/, "")

  describe "Overview" do
    test "names the node, its kind and its maker, under three tabs", %{conn: conn, scope: scope} do
      node = node_fixture(scope, name: "build-01")

      {:ok, lv, _html} = live(conn, node_path(scope, node))

      assert has_element?(lv, "h1#node-header-title", "build-01")
      assert has_element?(lv, "#node-public-id", node.public_id)
      assert has_element?(lv, "#node-kind", "Machine")
      assert has_element?(lv, "#node-state", "Never seen")

      assert has_element?(
               lv,
               "#node-made",
               "made by #{String.upcase(String.first(scope.user.email))}#{scope.user.email} (you), "
             )

      assert has_element?(lv, ~s{#node-made abbr[data-tip="#{scope.user.email} (you)"]})
      # About says who made it the same way.
      assert has_element?(lv, ~s{#node-about dd abbr[data-tip="#{scope.user.email} (you)"]})
      assert has_element?(lv, "#breadcrumb", "Machines")

      # The node's name, cut where the segment is short, is whole in its title; the fixed
      # words before it carry none.
      titled =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#breadcrumb .q-trail-link .truncate[title]")
        |> LazyHTML.attribute("title")

      assert titled == ["build-01"]
      refute has_element?(lv, "#breadcrumb .truncate[title='Nodes']")

      assert has_element?(lv, ~s{nav#node-tabs[aria-label="Machine"]})
      assert has_element?(lv, ~s{#node-tabs-overview[aria-current="page"]}, "Overview")

      assert has_element?(
               lv,
               ~s{#node-tabs-access_key[href="#{node_path(scope, node, "/access-key")}"]},
               "Access key"
             )

      assert has_element?(lv, "#node-tabs-settings.q-tabs-end", "Settings")
      assert lv |> element("#node-tabs") |> render() |> String.split("<a") |> length() == 4

      # No line sends the reader to a workspace's access keys: there are none.
      refute has_element?(lv, "#not-on-runs")
      refute render(lv) =~ "workspace access key"
    end

    test "says no instance and no run has reported yet", %{conn: conn, scope: scope} do
      node = node_fixture(scope)
      pool = pool_fixture(scope, instance_limit: 10)

      {:ok, lv, _html} = live(conn, node_path(scope, node))
      assert has_element?(lv, "#node-instances h2", "Machine")

      assert has_element?(
               lv,
               "#node-instances-none",
               "This machine has not reported yet."
             )

      render_async(lv)
      assert has_element?(lv, "#node-runs-none", "No run of this machine is in the record yet.")
      assert has_element?(lv, "#node-about-limit", "1: one machine")

      {:ok, lv, _html} = live(conn, node_path(scope, pool))
      assert has_element?(lv, "#node-kind", "Pool")
      assert has_element?(lv, "#node-instances h2", "Running machines")

      assert has_element?(
               lv,
               "#node-instances-none",
               "No machine of this pool has reported yet."
             )

      assert has_element?(lv, "#node-about-limit", "10")

      {:ok, _} = Nodes.update_node(scope, pool, %{instance_limit: ""})
      {:ok, lv, _html} = live(conn, node_path(scope, pool))
      assert has_element?(lv, "#node-about-limit", "No limit")
    end

    test "a tab is a patch of the page", %{conn: conn, scope: scope} do
      node = node_fixture(scope)
      {:ok, lv, _html} = live(conn, node_path(scope, node))

      lv |> element("#node-tabs-settings") |> render_click()
      assert_patch(lv, node_path(scope, node, "/settings"))
      assert has_element?(lv, "#node-form")

      lv |> element("#node-tabs-overview") |> render_click()
      assert_patch(lv, node_path(scope, node))
      assert has_element?(lv, "#node-overview")
    end

    test "a machine or pool of another workspace or organisation, or a deleted one, is not found",
         %{
           conn: conn,
           scope: scope
         } do
      other_workspace = node_fixture(%{scope | workspace: workspace_fixture(scope.organisation)})
      other_organisation = node_fixture(sign_up_fixture().scope)
      deleted = node_fixture(scope)
      {:ok, _} = Nodes.delete_node(scope, deleted)

      for node <- [other_workspace, other_organisation, deleted] do
        assert_raise Ecto.NoResultsError, fn -> live(conn, node_path(scope, node)) end
      end

      assert_raise Ecto.NoResultsError, fn -> live(conn, node_path(scope, "nd_nothing")) end
    end
  end

  describe "Settings › General" do
    test "renames a node; its kind and limit are shown, not changed", %{conn: conn, scope: scope} do
      node = node_fixture(scope, name: "build-01")
      {:ok, lv, _html} = live(conn, node_path(scope, node, "/settings"))

      assert has_element?(lv, "#settings-tab-general[aria-current=page]", "General")
      refute has_element?(lv, "#settings-tabs a", "Access keys")

      assert has_element?(
               lv,
               "#node-kind-field",
               "Machine: one computer that stays registered, such as build-01."
             )

      assert has_element?(lv, "#node-limit-field", "1: one machine.")
      refute has_element?(lv, "#node-form input[name='node[instance_limit]']")

      html = lv |> form("#node-form", node: %{name: "build-02"}) |> render_submit()
      assert html =~ "build-02 is saved."
      assert has_element?(lv, "h1#node-header-title", "build-02")
      assert %Node{name: "build-02", kind: :node} = Repo.get!(Node, node.id)
    end

    test "changes a pool's limit, and empties it for none", %{conn: conn, scope: scope} do
      pool = pool_fixture(scope, name: "spot-runners")
      {:ok, lv, _html} = live(conn, node_path(scope, pool, "/settings"))

      assert has_element?(lv, "#node-kind-field", "Pool")

      assert lv
             |> form("#node-form", node: %{instance_limit: "10001"})
             |> render_change() =~ "must be less than or equal to 10000"

      lv
      |> form("#node-form", node: %{name: "spot-runners", instance_limit: "10"})
      |> render_submit()

      assert Repo.get!(Node, pool.id).instance_limit == 10

      lv
      |> form("#node-form", node: %{name: "spot-runners", instance_limit: ""})
      |> render_submit()

      assert Repo.get!(Node, pool.id).instance_limit == nil
    end

    test "a member reads it, with nothing to change", %{scope: scope} do
      node = node_fixture(scope, name: "build-01")
      conn = member_conn(scope)

      {:ok, lv, _html} = live(conn, node_path(scope, node, "/settings"))

      assert has_element?(
               lv,
               "#node-settings-readonly",
               "Only owners and admins change these settings."
             )

      assert has_element?(lv, "#node-form input[name='node[name]'][disabled]")
      refute has_element?(lv, "#node-save")
      refute has_element?(lv, "#node-danger")

      render_hook(lv, "save", %{"node" => %{"name" => "mine"}})
      assert render(lv) =~ "Only owners and admins change machines."
      assert Repo.get!(Node, node.id).name == "build-01"
    end

    test "an admin changes it", %{scope: scope} do
      pool = pool_fixture(scope)
      conn = member_conn(scope, :admin)

      {:ok, lv, _html} = live(conn, node_path(scope, pool, "/settings"))
      assert has_element?(lv, "#node-save")
      assert has_element?(lv, "#node-danger")

      lv |> form("#node-form", node: %{instance_limit: "3"}) |> render_submit()
      assert Repo.get!(Node, pool.id).instance_limit == 3
    end

    test "an admin made a member while the page is open reads it, with nothing to change", %{
      scope: scope
    } do
      node = node_fixture(scope)
      %{user: user, membership: membership} = member_fixture(scope, :admin)
      conn = log_in_user(build_conn(), user)
      {:ok, lv, _html} = live(conn, node_path(scope, node, "/settings"))
      assert has_element?(lv, "#node-save")

      Repo.update!(Ecto.Changeset.change(membership, level: :member))
      send(lv.pid, {:membership_changed, %{organisation_id: scope.organisation.id}})

      assert has_element?(lv, "#node-settings-readonly")
      assert has_element?(lv, "#node-form input[name='node[name]'][disabled]")
      refute has_element?(lv, "#node-save")
      refute has_element?(lv, "#node-danger")
    end
  end

  describe "Settings › General, where an edition keeps a pool's limit from one who changes the rest" do
    # `node.set_limit` refused whoever asks (`Apiary.EditionStubs.NoLimit`): the owner
    # still holds `node.edit`.
    test "renames the pool, its limit shown disabled with a line that says so, and refuses a change of it",
         %{conn: conn, scope: scope} do
      pool = pool_fixture(scope, name: "spot-runners", instance_limit: 5)
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.NoLimit)

      {:ok, lv, _html} = live(conn, node_path(scope, pool, "/settings"))

      refute has_element?(lv, "#node-settings-readonly")
      refute has_element?(lv, "#node-form input[name='node[name]'][disabled]")

      assert has_element?(
               lv,
               "#node-form input[name='node[instance_limit]'][disabled][value='5']"
             )

      assert has_element?(lv, "#node-form", "You can't change the machine limit.")
      assert has_element?(lv, "#node-save")

      html = lv |> form("#node-form", node: %{name: "ci-runners"}) |> render_submit()
      assert html =~ "ci-runners is saved."
      assert %Node{name: "ci-runners", instance_limit: 5} = Repo.get!(Node, pool.id)

      # Sent all the same, as the page never sends it.
      render_hook(lv, "save", %{"node" => %{"name" => "ci-runners", "instance_limit" => "9"}})

      assert lv |> element("#flash-group") |> render() =~
               "You can&#39;t change the machine limit."

      assert has_element?(lv, "#node-save")
      assert %Node{name: "ci-runners", instance_limit: 5} = Repo.get!(Node, pool.id)
    end
  end

  describe "deleting a node" do
    test "from the danger zone, through its confirmation in place, back to the list",
         %{conn: conn, scope: scope} do
      node = node_fixture(scope, name: "build-01")
      {:ok, lv, _html} = live(conn, node_path(scope, node, "/settings"))
      refute has_element?(lv, "#delete-node-form")

      lv |> element("#delete-node-button") |> render_click()
      assert_patch(lv, node_path(scope, node, "/settings/delete"))
      refute has_element?(lv, "#delete-node-dialog")
      assert has_element?(lv, "#node-danger #delete-node #delete-node-form", "build-01 leaves")

      assert has_element?(
               lv,
               "#delete-node-form",
               "Its access keys are revoked, and a command not yet run is cancelled."
             )

      # The code is never named: the command not yet run is.
      refute has_element?(lv, "#delete-node-form", "enrolment")
      assert has_element?(lv, "#delete-node-confirming", "Delete build-01?")
      # No field to type: Cancel takes the focus, and the red button is ready.
      assert has_element?(lv, "#delete-node-confirming-cancel[phx-mounted]")
      assert has_element?(lv, "#delete-node-confirm:not([disabled])", "Yes, delete")

      # Cancel folds it.
      lv |> element("#delete-node-confirming-cancel") |> render_click()
      assert_patch(lv, node_path(scope, node, "/settings"))
      refute has_element?(lv, "#delete-node-form")

      lv |> element("#delete-node-button") |> render_click()

      {:ok, list, html} =
        lv
        |> form("#delete-node-form")
        |> render_submit()
        |> follow_redirect(conn, ~p"/#{scope.organisation}/#{scope.workspace}/machines")

      assert html =~ "build-01 is deleted."
      refute has_element?(list, "#node-#{node.public_id}")
      assert Nodes.list_nodes(scope) == []
      assert Repo.get!(Node, node.id).deleted_at
    end

    test "a member is refused the confirmation's path, and its event", %{scope: scope} do
      node = node_fixture(scope)
      conn = member_conn(scope)

      {:ok, lv, html} =
        live(conn, node_path(scope, node, "/settings/delete")) |> follow_redirect(conn)

      assert html =~ "Only owners and admins delete machines."
      refute has_element?(lv, "#delete-node-form")

      render_hook(lv, "delete", %{})
      assert render(lv) =~ "Only owners and admins delete machines."
      assert Repo.get!(Node, node.id).deleted_at == nil
    end

    test "a node deleted since the page opened is gone", %{conn: conn, scope: scope} do
      node = node_fixture(scope, name: "build-01")
      {:ok, lv, _html} = live(conn, node_path(scope, node, "/settings/delete"))
      {:ok, _} = Nodes.delete_node(scope, node)

      {:ok, _list, html} =
        lv
        |> form("#delete-node-form")
        |> render_submit()
        |> follow_redirect(conn, ~p"/#{scope.organisation}/#{scope.workspace}/machines")

      assert html =~ "This machine is gone: it was deleted."
    end
  end

  describe "instances" do
    setup :register_and_log_in_user

    defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

    defp none_line(lv) do
      lv
      |> element("#node-instances-none")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end

    test "a node's running instance, its run, and Clear instance", %{conn: conn, scope: scope} do
      node = node_fixture(scope, name: "build-01")
      instance = instance_fixture(node, instance_id: "i_1", name: "build-01.example.com")

      run =
        node_run_fixture(node, "i_1", %{
          about_title: "Fix the build",
          about_kind: "Implementation",
          about_subjects: [%{"type" => "ticket", "ref" => "ENG-17"}]
        })

      {:ok, lv, _html} = live(conn, node_path(scope, node))

      assert has_element?(lv, "#node-state", "Running")
      assert has_element?(lv, "#node-instance-name", "build-01.example.com")
      assert has_element?(lv, "#node-instance", "i_1")
      assert has_element?(lv, "#node-instance", "Running since")
      assert has_element?(lv, ~s{#node-instance a[href$="/runs/#{run.number}"]})

      assert has_element?(
               lv,
               "#node-instance-claim",
               "Each machine here is what Forager, run with this key, reports itself as."
             )

      refute render(lv) =~ "Once runners use"

      render_async(lv)

      assert has_element?(
               lv,
               "#node-runs-table #run-#{run.public_id} .q-rowlink",
               "Run #{run.number}"
             )

      assert has_element?(
               lv,
               "#node-runs-table #run-#{run.public_id} .q-rl-about",
               "Implementation · ticket ENG-17"
             )

      assert has_element?(lv, ~s{#node-runs-all[href*="node=#{node.public_id}"]})

      # Clear instance is addressed by the id of the instance's row, not the node's
      # instance id.
      lv |> element("#node-instance-clear") |> render_click()
      assert_patch(lv, node_path(scope, node, "/instances/#{instance.id}/clear"))
      # The instance's line is the confirmation, in place: no dialog.
      refute has_element?(lv, "#clear-instance-dialog")
      refute has_element?(lv, "#node-instance-clear")
      assert has_element?(lv, "#node-instance #clear-instance", "Clear build-01.example.com?")

      assert has_element?(
               lv,
               "#node-instance #clear-instance",
               "stopped without reporting that it stopped"
             )

      # Cancel puts the line back.
      lv |> element("#clear-instance-cancel") |> render_click()
      assert_patch(lv, node_path(scope, node))
      refute has_element?(lv, "#clear-instance")
      assert has_element?(lv, "#node-instance-clear")

      lv |> element("#node-instance-clear") |> render_click()
      lv |> element("#clear-instance-confirm", "Yes, clear") |> render_click()
      assert_patch(lv, node_path(scope, node))
      assert render(lv) =~ "build-01.example.com is cleared: its open run is marked lost."
      assert Repo.get!(Run, run.id).state == "lost"
      refute has_element?(lv, "#clear-instance-dialog")
      assert has_element?(lv, "#node-state", "Last seen")
      assert has_element?(lv, "#node-instance", "Last seen")
      refute has_element?(lv, "#node-instance-clear")
    end

    @tag needs: :factory
    test "a recent run of several workflows names the one it runs now, or ran last", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope, name: "build-01")
      ticket = %{"type" => "ticket", "ref" => "ENG-17"}
      about = %{about_kind: "analyze-feedback", about_subjects: [ticket]}
      [one, other] = for n <- 1..2, do: node_run_fixture(node, "i_#{n}", about)

      # Both start with analyze-feedback; the second goes on with review-changes.
      for {run, sessions} <- [
            {one, ["analyze-feedback"]},
            {other, ["analyze-feedback", "review-changes"]}
          ] do
        walk = %{state: :resolved, origin: :file, workflow: "analyze-feedback"}
        queued = queue_run!(scope, run, walk: walk, queued: [workflow: "analyze-feedback"])

        for {workflow, number} <- Enum.with_index(sessions, 1) do
          Repo.insert!(%SessionRecord{
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            run_id: run.id,
            dispatch_run_id: queued.id,
            session_number: number,
            workflow: workflow
          })
        end
      end

      {:ok, lv, _html} = live(conn, node_path(scope, node))
      render_async(lv)

      names = Apiary.Stages.workflow_names(scope.workspace)
      line = &"#{Apiary.Stages.workflow_name(names, &1)} · ticket ENG-17"
      about = &"#node-runs-table #run-#{&1.public_id} .q-rl-about"
      assert line.("analyze-feedback") != line.("review-changes")
      assert has_element?(lv, about.(one), line.("analyze-feedback"))
      assert has_element?(lv, about.(other), line.("review-changes"))
    end

    test "a pool's running instances, against its limit, and the starts refused", %{
      conn: conn,
      scope: scope
    } do
      pool = pool_fixture(scope, name: "spot-runners", instance_limit: 10)
      instance_fixture(pool, instance_id: "i_1", name: "spot-1")
      node_run_fixture(pool, "i_1")
      node_run_fixture(pool, "i_2")
      node_run_fixture(pool, "i_3", %{state: "completed"})

      Repo.update_all(from(n in Node, where: n.id == ^pool.id),
        set: [instance_limit_refused: 4, instance_limit_refused_at: ago(60)]
      )

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert has_element?(lv, "#node-state", "2 of 10 running")
      assert has_element?(lv, "#node-instances-count", "2 of 10 running")
      assert has_element?(lv, "#node-running tr", "spot-1")
      assert has_element?(lv, "#node-running tr", "i_2")
      refute has_element?(lv, "#node-running tr", "i_3")

      # An instance's name is cut, whole in its title, and its id beside it titled too.
      assert has_element?(lv, "#node-running .q-nm > .q-cut[title='spot-1']", "spot-1")
      assert has_element?(lv, "#node-running .q-nm > .q-side.q-mono[title='i_1']", "i_1")
      assert has_element?(lv, "#node-running .q-nm > .q-cut[title='i_2']", "i_2")
      assert has_element?(lv, "#node-refused", "4 runs did not start at the machine limit")

      {:ok, _} = Nodes.update_node(scope, pool, %{instance_limit: ""})
      send(lv.pid, :tick)
      assert has_element?(lv, "#node-state", "2 running")
    end

    test "a pool past its bound of recorded machines: the line to contact support, no number",
         %{conn: conn, scope: scope} do
      pool = pool_fixture(scope, name: "spot-runners")

      {:ok, lv, _html} = live(conn, node_path(scope, pool))
      refute has_element?(lv, "#node-over-bound")

      Repo.update_all(from(n in Node, where: n.id == ^pool.id),
        set: [instance_ids_over_bound: 3, instance_ids_over_bound_at: ago(60)]
      )

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert has_element?(
               lv,
               "#node-over-bound",
               "Contact support: some machines of this pool were not recorded."
             )

      refute has_element?(lv, "#node-over-bound", "3")
    end

    test "a single machine past the bound shows no line to contact support",
         %{conn: conn, scope: scope} do
      machine = node_fixture(scope, %{name: "build-01"})

      Repo.update_all(from(n in Node, where: n.id == ^machine.id),
        set: [instance_ids_over_bound: 3, instance_ids_over_bound_at: ago(60)]
      )

      {:ok, lv, _html} = live(conn, node_path(scope, machine))

      refute has_element?(lv, "#node-over-bound")
    end

    test "a running instance's id and Forager's version: cleaned, in its row and its title",
         %{conn: conn, scope: scope} do
      pool = pool_fixture(scope, name: "spot-runners", instance_limit: 10)
      node_run_fixture(pool, "i\u202E_9", %{forager_version: "0.7\u200B.0"})
      node_run_fixture(pool, "\u200B")

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert has_element?(lv, "#node-running .q-nm > .q-cut[title='i_9'] > bdi", "i_9")
      assert has_element?(lv, "#node-running tr", "0.7.0")
      # An id sent with nothing left to show is marked.
      assert has_element?(lv, "#node-running .q-nm > .q-cut[title='\uFFFD'] > bdi", "\uFFFD")
      refute lv |> element("#node-running") |> render() |> strip_ids() =~ ~r/[\x{202E}\x{200B}]/u
    end

    test "a pool whose instances were pruned says when its key was last used, not Never seen",
         %{conn: conn, scope: scope} do
      pool = pool_fixture(scope, name: "spot-runners")
      %{access_key: key} = Apiary.AccessKeysFixtures.node_key_fixture(scope, pool)
      instance_fixture(pool, instance_id: "i_1", seen_at: ago(2 * 86_400))
      two_days = ago(2 * 86_400)

      Repo.update_all(from(k in Apiary.AccessKeys.AccessKey, where: k.id == ^key.id),
        set: [last_used_at: two_days]
      )

      assert Nodes.prune_instances() >= 1

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert has_element?(lv, "#node-state", "Last seen")
      refute has_element?(lv, "#node-state", "Never seen")

      # Its instances went a day after they were last seen: none is running.
      assert none_line(lv) ==
               "No machine of this pool is running. A machine shows here while it runs."

      refute has_element?(lv, "#node-instances-idle")

      assert has_element?(
               lv,
               ~s{#node-state-seen[datetime="#{DateTime.to_iso8601(two_days)}"]}
             )

      # A revoked key was seen too.
      {:ok, _} = Apiary.AccessKeys.revoke_access_key(scope, key)
      {:ok, lv, _html} = live(conn, node_path(scope, pool))
      assert has_element?(lv, "#node-state", "Last seen")

      # Running, it says so, whatever its keys' use.
      node_run_fixture(pool, "i_2")
      send(lv.pid, :tick)
      assert has_element?(lv, "#node-state", "1 running")
    end

    test "a node or a pool with no instance and no key used says Never seen", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope, name: "build-01")
      pool = pool_fixture(scope, name: "spot-runners")
      Apiary.AccessKeysFixtures.node_key_fixture(scope, pool)

      for target <- [node, pool] do
        {:ok, lv, _html} = live(conn, node_path(scope, target))
        assert has_element?(lv, "#node-state", "Never seen")
      end

      # Never seen: the lines that say none has reported yet, the pool's and the node's.
      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert none_line(lv) ==
               "No machine of this pool has reported yet. A machine shows here while it runs."

      {:ok, lv, _html} = live(conn, node_path(scope, node))

      assert none_line(lv) ==
               "This machine has not reported yet. It shows here once it runs, running or when it was last seen."
    end

    test "says when a pool's last instance was seen, once none runs", %{conn: conn, scope: scope} do
      pool = pool_fixture(scope)
      instance_fixture(pool, instance_id: "i_1", seen_at: ago(3600))

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert has_element?(lv, "#node-state", "Last seen")
      assert has_element?(lv, "#node-instances-idle", "None is running")
      refute has_element?(lv, "#node-instances-none")
    end

    test "follows the instances as they are seen and as their runs change", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope)
      {:ok, lv, _html} = live(conn, node_path(scope, node))
      assert has_element?(lv, "#node-state", "Never seen")

      # The page follows the workspace's nodes and its runs; a change is read again.
      subscribers = fn topic -> for {pid, _} <- Registry.lookup(Apiary.PubSub, topic), do: pid end
      assert lv.pid in subscribers.(Nodes.topic(scope.workspace.id))
      assert lv.pid in subscribers.(Apiary.Runs.topic(scope.workspace.id))

      :ok = Nodes.seen(node, %{instance_id: "i_live", name: "build-02.example.com"})
      send(lv.pid, :reload)
      assert has_element?(lv, "#node-state", "Last seen")
      assert has_element?(lv, "#node-instance-name", "build-02.example.com")

      node_run_fixture(node, "i_live")
      send(lv.pid, :tick)
      assert has_element?(lv, "#node-state", "Running")
    end

    test "a pool's instance is cleared from its row's menu", %{conn: conn, scope: scope} do
      pool = pool_fixture(scope)
      run = node_run_fixture(pool, "i_1")

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      # An instance with no row is addressed by its newest open run's public id.
      lv |> element("#node-instance-#{run.public_id}-clear") |> render_click()
      assert_patch(lv, node_path(scope, pool, "/runs/#{run.public_id}/clear-instance"))
      # Its row is the confirmation, in place of its cells.
      row = "#node-running tr#node-instance-#{run.public_id}.q-confirming"
      assert has_element?(lv, "#{row} #clear-instance", "Clear i_1?")
      refute has_element?(lv, "#{row} [id$='-menu']")
      lv |> element("#{row} #clear-instance-confirm") |> render_click()
      assert Repo.get!(Run, run.id).state == "lost"
    end

    test "an instance that does not run now confirms its clearing at the top of the instances",
         %{conn: conn, scope: scope} do
      node = node_fixture(scope)

      instance =
        instance_fixture(node,
          instance_id: "i_1",
          name: "build-01.example.com",
          seen_at: ago(3600)
        )

      {:ok, lv, _html} = live(conn, node_path(scope, node, "/instances/#{instance.id}/clear"))
      refute has_element?(lv, "#clear-instance-dialog")
      assert has_element?(lv, "#node-instances #clear-instance", "Clear build-01.example.com?")
      assert has_element?(lv, "#node-instance", "Last seen")

      lv |> element("#clear-instance-confirm") |> render_click()
      assert_patch(lv, node_path(scope, node))
      assert render(lv) =~ "build-01.example.com is cleared."
      refute has_element?(lv, "#clear-instance")
    end

    test "an instance the node does not have has no confirmation", %{conn: conn, scope: scope} do
      node = node_fixture(scope)

      for rest <- [
            "/instances/#{Ecto.UUID.generate()}/clear",
            "/runs/rn_0123456789abcdef/clear-instance"
          ] do
        {:ok, _lv, html} = live(conn, node_path(scope, node, rest)) |> follow_redirect(conn)
        assert html =~ "That machine is not here."
      end
    end

    test "the node's instance id is not an address of the instance", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope)
      instance_fixture(node, instance_id: "i_1", name: "build-01.example.com")
      run = node_run_fixture(node, "i_1")

      for rest <- ["/instances/i_1/clear", "/runs/i_1/clear-instance"] do
        {:ok, lv, html} = live(conn, node_path(scope, node, rest)) |> follow_redirect(conn)
        assert html =~ "That machine is not here."
        refute has_element?(lv, "#clear-instance")
      end

      assert Repo.get!(Run, run.id).state == "pending"
    end

    test "a running instance is cleared by its row's id, the audit entry as before", %{
      conn: conn,
      scope: scope
    } do
      pool = pool_fixture(scope)
      instance = instance_fixture(pool, instance_id: "i_1", name: "spot-1")
      run = node_run_fixture(pool, "i_1")

      {:ok, lv, _html} = live(conn, node_path(scope, pool))

      assert has_element?(
               lv,
               ~s{#node-instance-#{instance.id}-clear[href="#{node_path(scope, pool, "/instances/#{instance.id}/clear")}"]}
             )

      refute render(lv) =~ "/instances/i_1/"

      {:ok, lv, _html} = live(conn, node_path(scope, pool, "/instances/#{instance.id}/clear"))

      assert has_element?(
               lv,
               "#node-running tr#node-instance-#{instance.id}.q-confirming #clear-instance",
               "Clear spot-1?"
             )

      lv |> element("#clear-instance-confirm") |> render_click()
      assert_patch(lv, node_path(scope, pool))
      assert render(lv) =~ "spot-1 is cleared: its open run is marked lost."
      assert Repo.get!(Run, run.id).state == "lost"

      assert %{cleared_at: %DateTime{}, cleared_by_id: cleared_by} =
               Repo.get!(Apiary.Nodes.Instance, instance.id)

      assert cleared_by == scope.user.id

      entry =
        Repo.one!(
          from e in Apiary.Audit.Entry,
            where: e.action == "node.clear_instance" and e.subject_id == ^pool.id
        )

      assert entry.details == %{"instance_id" => "i_1", "name" => "spot-1", "runs" => 1}
    end

    test "the 16 raw bytes of a row's id are not an address of the instance", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope)
      instance = instance_fixture(node, instance_id: "i_1", name: "build-01.example.com")
      run = node_run_fixture(node, "i_1")

      # A row whose id is 16 bytes that also read as text, so the address can carry them.
      raw = "abcdefghijklmnop"
      {:ok, id} = Ecto.UUID.cast(raw)

      Repo.update_all(from(i in Apiary.Nodes.Instance, where: i.id == ^instance.id),
        set: [id: id]
      )

      {:ok, lv, _html} = live(conn, node_path(scope, node, "/instances/#{id}/clear"))
      assert has_element?(lv, "#node-instance #clear-instance", "Clear build-01.example.com?")

      encoded = for <<byte <- raw>>, into: "", do: "%" <> Base.encode16(<<byte>>)

      {:ok, lv, html} =
        live(conn, node_path(scope, node, "/instances/#{encoded}/clear"))
        |> follow_redirect(conn)

      assert html =~ "That machine is not here."
      refute has_element?(lv, "#clear-instance")
      assert Repo.get!(Run, run.id).state == "pending"
    end

    test "the page's DOM ids name an instance by its row or its newest open run, never by the node's instance id",
         %{conn: conn, scope: scope} do
      pool = pool_fixture(scope)
      instance = instance_fixture(pool, instance_id: "i-alpha-41", name: "spot-1")
      node_run_fixture(pool, "i-alpha-41")
      run = node_run_fixture(pool, "i-beta-42")

      dom_ids = fn lv ->
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[id]")
        |> LazyHTML.attribute("id")
      end

      refute_instance_ids = fn lv ->
        ids = dom_ids.(lv)
        assert ids != []
        refute Enum.any?(ids, &(&1 =~ "alpha-41" or &1 =~ "beta-42"))
      end

      {:ok, lv, _html} = live(conn, node_path(scope, pool))
      assert has_element?(lv, "#node-running tr#node-instance-#{instance.id}", "spot-1")
      assert has_element?(lv, "#node-instance-#{instance.id}-menu")
      assert has_element?(lv, "#node-instance-#{instance.id}-clear")
      assert has_element?(lv, "#node-running tr#node-instance-#{run.public_id}", "i-beta-42")
      assert has_element?(lv, "#node-instance-#{run.public_id}-menu")
      assert has_element?(lv, "#node-instance-#{run.public_id}-clear")
      refute_instance_ids.(lv)

      {:ok, lv, _html} = live(conn, node_path(scope, pool, "/instances/#{instance.id}/clear"))
      assert has_element?(lv, "tr#node-instance-#{instance.id}.q-confirming", "Clear spot-1?")
      refute_instance_ids.(lv)

      {:ok, lv, _html} =
        live(conn, node_path(scope, pool, "/runs/#{run.public_id}/clear-instance"))

      assert has_element?(
               lv,
               "tr#node-instance-#{run.public_id}.q-confirming",
               "Clear i-beta-42?"
             )

      refute_instance_ids.(lv)
    end

    test "an instance with no row is cleared by its newest open run", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope)
      run = node_run_fixture(node, "i_9")

      {:ok, lv, _html} = live(conn, node_path(scope, node))

      assert has_element?(
               lv,
               ~s{#node-instance-clear[href="#{node_path(scope, node, "/runs/#{run.public_id}/clear-instance")}"]}
             )

      {:ok, lv, _html} =
        live(conn, node_path(scope, node, "/runs/#{run.public_id}/clear-instance"))

      assert has_element?(lv, "#node-instance #clear-instance", "Clear i_9?")
      lv |> element("#clear-instance-confirm") |> render_click()
      assert_patch(lv, node_path(scope, node))
      assert render(lv) =~ "i_9 is cleared: its open run is marked lost."
      assert Repo.get!(Run, run.id).state == "lost"

      # Its run has ended: the address names no instance to clear.
      {:ok, _lv, html} =
        live(conn, node_path(scope, node, "/runs/#{run.public_id}/clear-instance"))
        |> follow_redirect(conn)

      assert html =~ "That machine is not here."
    end

    test "another node's or another workspace's ids are not this node's instances", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope)
      sibling = node_fixture(scope)
      sibling_instance = instance_fixture(sibling, instance_id: "i_1")
      sibling_run = node_run_fixture(sibling, "i_1")

      elsewhere = node_fixture(%{scope | workspace: workspace_fixture(scope.organisation)})
      elsewhere_instance = instance_fixture(elsewhere, instance_id: "i_1")
      elsewhere_run = node_run_fixture(elsewhere, "i_1")

      # This node runs the same instance id: the others' ids still do not reach it.
      instance_fixture(node, instance_id: "i_1")
      this_run = node_run_fixture(node, "i_1")

      for rest <- [
            "/instances/#{sibling_instance.id}/clear",
            "/runs/#{sibling_run.public_id}/clear-instance",
            "/instances/#{elsewhere_instance.id}/clear",
            "/runs/#{elsewhere_run.public_id}/clear-instance"
          ] do
        {:ok, lv, html} = live(conn, node_path(scope, node, rest)) |> follow_redirect(conn)
        assert html =~ "That machine is not here.", rest
        refute has_element?(lv, "#clear-instance")
      end

      for run <- [sibling_run, elsewhere_run, this_run],
          do: assert(Repo.get!(Run, run.id).state == "pending")
    end

    test "a malformed id, invalid UTF-8 among them, is no instance", %{conn: conn, scope: scope} do
      node = node_fixture(scope)
      node_run_fixture(node, "i_1")

      for rest <- [
            "/instances/not-a-uuid/clear",
            "/instances/%FF%FE/clear",
            "/instances/rn_0123456789abcdef/clear",
            "/runs/rn_%FF%FE%FD%FC%FB%FA%F9%F8%F7%F6%F5%F4%F3%F2%F1%F0/clear-instance",
            "/runs/%C3%28/clear-instance",
            "/runs/#{Ecto.UUID.generate()}/clear-instance"
          ] do
        {:ok, _lv, html} = live(conn, node_path(scope, node, rest)) |> follow_redirect(conn)
        assert html =~ "That machine is not here.", rest
      end
    end

    test "a member sees the instances, not Clear instance, and is refused it", %{scope: scope} do
      node = node_fixture(scope)
      instance = instance_fixture(node, instance_id: "i_1")
      run = node_run_fixture(node, "i_1")
      conn = member_conn(scope)

      {:ok, lv, _html} = live(conn, node_path(scope, node))
      assert has_element?(lv, "#node-state", "Running")
      refute has_element?(lv, "#node-instance-clear")

      for rest <- ["/instances/#{instance.id}/clear", "/runs/#{run.public_id}/clear-instance"] do
        {:ok, _lv, html} = live(conn, node_path(scope, node, rest)) |> follow_redirect(conn)
        assert html =~ "Only owners and admins clear machines."
      end

      {:ok, lv, _html} =
        live(conn, node_path(scope, node, "/instances/#{instance.id}/clear"))
        |> follow_redirect(conn)

      refute has_element?(lv, "#clear-instance")

      render_hook(lv, "clear_instance", %{})
      assert render(lv) =~ "Only owners and admins clear machines."
      assert Repo.get!(Run, run.id).state == "pending"
    end
  end
end

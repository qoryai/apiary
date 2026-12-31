defmodule ApiaryWeb.WorkspaceLive.OverviewTest do
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures
  import Apiary.RunListFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [understood_result: 0]

  alias Apiary.AccessKeys
  alias Apiary.Repo
  alias Apiary.Runs.Projector
  alias Apiary.WorkItems
  alias ApiaryWeb.WorkspaceLive.Overview

  setup :register_and_log_in_user

  # A workspace's set-up is finished: a link to it leads to its first page.
  setup do
    Apiary.Edition.put_test_stub(Apiary.EditionStubs.SetUpFinished)
  end

  # A change is read again when the test says so (`flush/1`), so no test waits on a clock.
  setup do
    Application.put_env(:apiary, ApiaryWeb.WorkspaceLive.Overview,
      coalesce: 3_600_000,
      refresh: 3_600_000
    )

    :ok
  end

  defp open(conn, scope) do
    {:ok, view, _html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")
    render_async(view, 5_000)
    view
  end

  # Whether the page heard a change since it last read.
  defp heard?(view), do: :sys.get_state(view.pid).socket.assigns.flush?

  # The read that follows a change the page heard.
  defp flush(view) do
    assert heard?(view)
    send(view.pid, :flush)
    render_async(view, 5_000)
  end

  # Makes the work item a test one, as a trial's is: it has no source.
  defp test!(work_item) do
    {1, _rows} =
      Repo.update_all(
        from(w in Apiary.WorkItems.WorkItem, where: w.id == ^work_item.id),
        set: [
          test: true,
          connection_id: nil,
          adapter_id: nil,
          item_id: nil,
          external_ref: nil,
          url: nil
        ]
      )
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace("&#39;", "'")
    |> String.replace("&quot;", "\"")
    |> String.replace(~r/\s+/, " ")
    |> String.replace(~r/\s+([,.;:])/, "\\1")
    |> String.trim()
  end

  defp as_member(%{scope: scope}) do
    %{user: member} = member_fixture(scope, :member)
    log_in_user(build_conn(), member)
  end

  test "has the page header, and links the lists whole: nothing carries a target here",
       %{conn: conn, scope: scope} do
    view = open(conn, scope)

    assert has_element?(view, "h1#page-header-title", scope.workspace.name)
    assert has_element?(view, "#nav-overview[aria-current='page']")
    assert has_element?(view, "#nav-runs[href='#{workspace_path(scope, "/runs")}']")
    assert has_element?(view, "#nav-network[href='#{workspace_path(scope, "/network")}']")
  end

  test "the breadcrumb ends with Overview, the page itself", %{conn: conn, scope: scope} do
    view = open(conn, scope)

    assert crumbs(view) == [{"Overview", nil}]
    assert has_element?(view, "#breadcrumb [aria-current=page]", "Overview")
  end

  describe "the empty workspace" do
    # Without the `factory` feature, whose set-up takes the box's place
    # (`ApiaryWeb.WorkspaceLive.OverviewSetupTest`).
    setup do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      Apiary.EditionStubs.HidesNamed.put([:factory])
    end

    @step_2_text "Run one command on the machine, or generate a key for a CI or another system."

    @two_ways "Two ways to connect a machine Connect with a command. For a laptop or a server you can open a terminal on: you run one command there, and the key's secret never leaves the machine. Generate a key in the browser. For a CI job, a pool, or a machine you can't type on: this page shows the key's secret once, and you copy it into that system. You choose one for each machine or pool, once you have added it."

    # Nobody sets a pool's instance limit, as `Apiary.EditionStubs.NoLimit` has it, and the
    # features the test names are hidden, as `Apiary.EditionStubs.HidesNamed` has them.
    defmodule NoLimitHidesNamed do
      @moduledoc false
      defdelegate check(scope, action, subject), to: Apiary.EditionStubs.NoLimit
      defdelegate hidden(scope), to: Apiary.EditionStubs.HidesNamed
    end

    # The ids of step 2's buttons, in their order, and those shown as primary.
    defp ways(view) do
      doc = view |> element("#onboarding-ways") |> render() |> LazyHTML.from_fragment()

      {doc |> LazyHTML.query(".btn") |> LazyHTML.attribute("id"),
       doc |> LazyHTML.query(".btn-primary") |> LazyHTML.attribute("id")}
    end

    test "no node: the box is the page, step 1 current, leading to a new node, nothing else renders",
         %{conn: conn, scope: scope} do
      {:ok, view, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}")

      assert html =~ scope.workspace.name

      assert html =~
               ~r{<title[^>]*>\s*#{Regex.escape(scope.workspace.name)} · #{Regex.escape(scope.organisation.name)} · Qory Apiary\s*</title>}

      # No filler under the title: the name says which workspace it is.
      refute html =~ "The workspace of the #{scope.organisation.name} organisation."
      refute html =~ ~r/<abbr[^>]*>(hive|apiary)<\/abbr>/

      assert has_element?(view, "#onboarding[data-step='1'] h2", "Send your first run")
      refute has_element?(view, ".q-onb-after")
      assert has_element?(view, "#onboarding .q-step-current", "Add a machine")

      assert has_element?(
               view,
               "#onboarding .q-steps li:nth-child(1)",
               "One per machine, or a pool of machines that share one key."
             )

      assert text(view, "#onboarding") =~
               "Nothing has posted to this workspace yet. A machine posts once it is connected."

      assert has_element?(view, "#onboarding .q-steps li:nth-child(2)", "Connect it")
      assert text(view, "#onboarding") =~ @step_2_text
      refute text(view, "#onboarding") =~ "qory access-key create"
      refute text(view, "#onboarding") =~ ~r/approv/i

      assert has_element?(
               view,
               "#onboarding-new-node[href='#{workspace_path(scope, "/machines/new")}']",
               "New machine"
             )

      assert has_element?(
               view,
               "#onboarding-new-pool[href='#{workspace_path(scope, "/machines/new-pool")}']",
               "New pool"
             )

      refute has_element?(view, "#onboarding-nodes")
      refute has_element?(view, "#onboarding-members")
      refute has_element?(view, "#onboarding-pending")
      refute has_element?(view, "#onboarding-target")
      refute has_element?(view, "#onboarding-enrol")
      refute has_element?(view, "#onboarding-generate")
      refute has_element?(view, "#onboarding-members-key")

      # Beside the steps, the two ways explained, and no command: none is got yet.
      assert text(view, "#onboarding-panel") =~ @two_ways
      refute has_element?(view, "#onboarding-command")
      refute text(view, "#onboarding") =~ ~r/qec[a-z]?_/
      refute text(view, "#onboarding") =~ "enrolment code"

      assert has_element?(view, "#onboarding", "Listening for the first post from a machine.")
      # Nothing in it asks for a workspace key.
      refute text(view, "#onboarding") =~ "Create an access key"
      refute has_element?(view, "#onboarding-create")
      refute has_element?(view, "#onboarding a[href*='settings/keys']")
      refute has_element?(view, "#overview-graphs")

      {:ok, _lv, html} =
        view
        |> element("#onboarding-new-node")
        |> render_click()
        |> follow_redirect(conn, workspace_path(scope, "/machines/new"))

      assert html =~ "New machine"
    end

    test "no node, one an edition keeps a pool's limit from: New machine, no New pool",
         %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(NoLimitHidesNamed)
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='1']")
      assert has_element?(view, "#onboarding-new-node", "New machine")
      refute has_element?(view, "#onboarding-new-pool")
      refute has_element?(view, "#onboarding-members")

      assert has_element?(view, "#onboarding .q-steps li:nth-child(1)", "One per machine.")
      refute text(view, "#onboarding") =~ "a pool of machines that share one key"
    end

    test "no node, a member: no buttons, who adds one instead", %{scope: scope} = ctx do
      view = open(as_member(ctx), scope)

      assert has_element?(view, "#onboarding[data-step='1']")

      assert has_element?(
               view,
               "#onboarding-members",
               "An owner or admin adds machines and connects them."
             )

      assert text(view, "#onboarding") =~ @step_2_text
      # A member, who may not set a pool's limit, sees no New pool and reads the step so.
      assert has_element?(view, "#onboarding .q-steps li:nth-child(1)", "One per machine.")
      refute has_element?(view, "#onboarding-new-node")
      refute has_element?(view, "#onboarding-new-pool")
      refute has_element?(view, "#onboarding-members-key")

      # The two ways are explained, but "you" choose nothing: an owner or admin does.
      assert text(view, "#onboarding-panel") =~ "Two ways to connect a machine"
      refute has_element?(view, "#onboarding-choose")
      refute text(view, "#onboarding") =~ "You choose one for each node"
    end

    test "a node, no key: step 2 current, both ways for the newest node, the command first", %{
      conn: conn,
      scope: scope
    } do
      pool_fixture(scope, %{name: "spot-runners"})
      node = node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      tab = workspace_path(scope, "/machines/#{node.public_id}/access-key")

      assert has_element?(view, "#onboarding[data-step='2'] h2", "Send your first run")
      assert has_element?(view, "#onboarding .q-step-done", "Add a machine")
      assert has_element?(view, "#onboarding .q-step-current", "Connect it")

      assert text(view, "#onboarding") =~
               "A machine or pool is connected once it has a key. Qory Apiary keeps only the key's public half."

      assert text(view, "#onboarding") =~ @step_2_text

      # The newest node or pool with no key, its name linking to its Access key tab.
      assert text(view, "#onboarding-target") == "build-01 has no key yet."
      assert has_element?(view, "#onboarding-target a[href='#{tab}']", "build-01")

      # The panel asks how, the ways as rows, the command first and primary.
      assert text(view, "#onboarding-ask") == "How do you want to connect build-01?"
      assert ways(view) == {["onboarding-enrol", "onboarding-generate"], ["onboarding-enrol"]}

      assert text(view, "#onboarding-way-enrol") ==
               "Connect with a command For a laptop or a server you can open a terminal on. Get the command"

      assert text(view, "#onboarding-way-generate") ==
               "Generate a key in the browser For a CI job, a pool of short-lived machines, or a machine you can't type on. Generate a key"

      assert has_element?(
               view,
               "#onboarding-enrol[phx-click='get_command'][aria-label='Get the command for build-01']",
               "Get the command"
             )

      assert has_element?(
               view,
               "#onboarding-generate[href='#{tab}/generate'][aria-label='Generate a key for build-01']",
               "Generate a key"
             )

      refute has_element?(view, "#onboarding-nodes")
      refute has_element?(view, "#onboarding-members-key")
      refute has_element?(view, "#onboarding-new-node")
      refute has_element?(view, "#onboarding-pending")
      refute has_element?(view, "#onboarding-command")
      refute has_element?(view, "#overview-graphs")
      assert AccessKeys.list_enrolment_codes(scope, node) == []
    end

    test "Get the command shows the command in the box, once, in no address, flash, title or log",
         %{conn: conn, scope: scope} do
      node = node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      path = ~p"/#{scope.organisation}/#{scope.workspace}"
      server = ApiaryWeb.Endpoint.url()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          view |> element("#onboarding-enrol") |> render_click()
        end)

      [row] = AccessKeys.list_enrolment_codes(scope, node)
      command = text(view, "#onboarding-command")
      ["qory", "access-key", "enrol", ^server, code] = String.split(command, " ")

      assert code =~
               ~r/\A#{Regex.escape(Apiary.AccessKeys.EnrolmentCode.prefix(:node))}[0-9A-Z]{26}\./

      # The defaults, no question asked.
      assert is_nil(row.label_hint)

      assert has_element?(view, "#onboarding-command-copy", "Copy command")
      assert has_element?(view, "#onboarding-panel", "What you run on build-01")

      assert text(view, "#onboarding-works") ==
               "It works once, until #{ApiaryWeb.Format.time(row.expires_at)}. This is the only time it is shown."

      assert text(view, "#onboarding-waiting") =~ "Waiting for build-01 to run it."
      refute has_element?(view, "#onboarding-ways")

      # The test server is localhost: machines can't reach it, and the box says so.
      assert text(view, "#onboarding-unreachable") =~ "Machines can't reach"

      # Nowhere else: the address, the flash, the title, the log, the state as inspected.
      refute path =~ code
      refute view |> element("#flash-group") |> render() =~ code
      refute page_title(view) =~ code
      refute log =~ code
      deep = &inspect(&1, limit: :infinity, printable_limit: :infinity)
      refute deep.(:sys.get_state(view.pid)) =~ code
      refute deep.(:sys.get_status(view.pid)) =~ code

      # A second click makes no second command.
      render_hook(view, "get_command", %{})
      assert [_one] = AccessKeys.list_enrolment_codes(scope, node)
      assert text(view, "#onboarding-command") == command

      # Opened again, the box asks again: the command is not shown.
      {:ok, again, html} = live(conn, path)
      refute html =~ code
      refute has_element?(again, "#onboarding-command")
      assert has_element?(again, "#onboarding-enrol")
    end

    test "for a node behind the default gateway, the command goes through it, under its notice",
         %{conn: conn, scope: scope} do
      gateway_fixture(scope, name: "edge-01", url: "https://edge.example.com")
      node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      server = ApiaryWeb.Endpoint.url()

      view |> element("#onboarding-enrol") |> render_click()

      assert [
               "qory",
               "access-key",
               "enrol",
               "--via",
               "https://edge.example.com",
               ^server,
               _code
             ] = view |> text("#onboarding-command") |> String.split(" ")

      assert text(view, "#onboarding-gateway") ==
               "Runs of build-01 go through the gateway edge-01, at https://edge.example.com. edge-01 has no active access key, so it isn't connected."

      assert text(view, "#onboarding-via-ca") ==
               "If edge-01's certificate is signed by a private certificate authority, add --via-ca-file and that authority's PEM file."

      # The notice above the command, the line under it.
      html = view |> element("#onboarding-panel") |> render()
      [before, after_command] = String.split(html, ~s(id="onboarding-command"), parts: 2)
      assert before =~ ~s(id="onboarding-gateway")
      assert after_command =~ ~s(id="onboarding-via-ca")
    end

    test "a gateway URL a shell would act on is quoted in the box's command", %{
      conn: conn,
      scope: scope
    } do
      # The brackets of an IPv6 host are a pattern to some shells.
      url = "https://[2001:db8::1]:8443"
      gateway_fixture(scope, name: "edge-01", url: url)
      node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      view |> element("#onboarding-enrol") |> render_click()

      assert text(view, "#onboarding-command") =~
               ~r/\Aqory access-key enrol --via 'https:\/\/\[2001:db8::1\]:8443' #{Regex.escape(ApiaryWeb.Endpoint.url())} #{Regex.escape(Apiary.AccessKeys.EnrolmentCode.prefix(:node))}/
    end

    test "for a node that goes direct, the command carries no --via and no gateway line", %{
      conn: conn,
      scope: scope
    } do
      gateway_fixture(scope, name: "edge-01", url: "https://edge.example.com")
      node_fixture(scope, %{name: "build-01", gateway_choice: "direct"})
      view = open(conn, scope)
      server = ApiaryWeb.Endpoint.url()

      view |> element("#onboarding-enrol") |> render_click()

      assert ["qory", "access-key", "enrol", ^server, _code] =
               view |> text("#onboarding-command") |> String.split(" ")

      refute has_element?(view, "#onboarding-gateway")
      refute has_element?(view, "#onboarding-via-ca")
    end

    test "for a node on Default gateway while none is the default, the command is as for a direct one",
         %{conn: conn, scope: scope} do
      gateway = gateway_fixture(scope, name: "edge-01", url: "https://edge.example.com")
      node = node_fixture(scope, %{name: "build-01"})
      assert node.gateway_choice == :default

      Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^gateway.id),
        set: [default_gateway: false]
      )

      view = open(conn, scope)
      server = ApiaryWeb.Endpoint.url()
      view |> element("#onboarding-enrol") |> render_click()

      assert ["qory", "access-key", "enrol", ^server, _code] =
               view |> text("#onboarding-command") |> String.split(" ")

      refute has_element?(view, "#onboarding-gateway")
      refute has_element?(view, "#onboarding-via-ca")
    end

    test "the machine running the command moves the box on, and the command is gone", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      view |> element("#onboarding-enrol") |> render_click()
      code = text(view, "#onboarding-command") |> String.split(" ") |> List.last()

      %{access_key: key} = enrolled_key_fixture(scope, node)
      send(view.pid, {:key_enrolled, %{key_id: key.key_id, node_id: node.id}})

      assert has_element?(view, "#onboarding[data-step='3']")
      assert has_element?(view, "#onboarding .q-step-done", "Connect it")
      refute has_element?(view, "#onboarding-command")
      refute render(view) =~ code
      assert is_nil(:sys.get_state(view.pid).socket.assigns.command)
    end

    test "a command cancelled on the node's tab is let go, and the box asks again", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      view |> element("#onboarding-enrol") |> render_click()
      code = text(view, "#onboarding-command") |> String.split(" ") |> List.last()
      [row] = AccessKeys.list_enrolment_codes(scope, node)

      {:ok, _} = AccessKeys.cancel_code(scope, row)

      refute has_element?(view, "#onboarding-command")
      refute has_element?(view, "#onboarding-waiting")
      refute render(view) =~ code
      assert is_nil(:sys.get_state(view.pid).socket.assigns.command)
      assert has_element?(view, "#onboarding-enrol", "Get the command")
    end

    test "a command that expires is let go, and the box asks again", %{
      conn: conn,
      scope: scope
    } do
      node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      view |> element("#onboarding-enrol") |> render_click()
      code = text(view, "#onboarding-command") |> String.split(" ") |> List.last()
      %{code_id: code_id} = :sys.get_state(view.pid).socket.assigns.command

      send(view.pid, {:command_expired, code_id})

      refute has_element?(view, "#onboarding-command")
      refute render(view) =~ code
      assert has_element?(view, "#onboarding-enrol", "Get the command")
    end

    test "a member is refused Get the command, and nothing is made", %{scope: scope} = ctx do
      node = node_fixture(scope, %{name: "build-01"})
      view = open(as_member(ctx), scope)

      refute has_element?(view, "#onboarding-enrol")
      render_hook(view, "get_command", %{})

      assert view |> element("#flash-group") |> render() =~
               "Only owners and admins connect a machine."

      refute has_element?(view, "#onboarding-command")
      assert AccessKeys.list_enrolment_codes(scope, node) == []
    end

    test "a pool, no key: generating its key comes first and primary", %{
      conn: conn,
      scope: scope
    } do
      node_fixture(scope, %{name: "build-01"})
      pool = pool_fixture(scope, %{name: "spot-runners"})
      view = open(conn, scope)
      tab = workspace_path(scope, "/machines/#{pool.public_id}/access-key")

      assert text(view, "#onboarding-target") == "spot-runners has no key yet."
      assert has_element?(view, "#onboarding-target a[href='#{tab}']", "spot-runners")

      assert ways(view) ==
               {["onboarding-generate", "onboarding-enrol"], ["onboarding-generate"]}

      assert has_element?(
               view,
               "#onboarding-generate[href='#{tab}/generate'][aria-label='Generate a key for spot-runners']"
             )

      assert has_element?(
               view,
               "#onboarding-enrol[phx-click='get_command'][aria-label='Get the command for spot-runners']"
             )

      {:ok, _lv, html} =
        view
        |> element("#onboarding-generate")
        |> render_click()
        |> follow_redirect(conn, "#{tab}/generate")

      assert html =~ "Generate a key for spot-runners"
    end

    test "a node, no key, a member: who connects it, no way to do it, and Go to nodes",
         %{scope: scope} = ctx do
      node_fixture(scope, %{name: "build-01"})
      view = open(as_member(ctx), scope)

      assert has_element?(view, "#onboarding[data-step='2']")

      assert has_element?(
               view,
               "#onboarding-members-key",
               "An owner or admin connects build-01."
             )

      assert has_element?(
               view,
               "#onboarding-nodes[href='#{workspace_path(scope, "/machines")}']",
               "Go to Machines"
             )

      refute has_element?(view, "#onboarding-target")
      refute has_element?(view, "#onboarding-enrol")
      refute has_element?(view, "#onboarding-generate")
      refute has_element?(view, "#onboarding a[href*='/access-key']")
      refute text(view, "#onboarding") =~ "You choose one for each node"
    end

    test "a node whose only key is revoked has no key: step 2, named", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope, %{name: "build-01"})
      %{access_key: key} = node_key_fixture(scope, node, %{label: "build-01"})
      {:ok, _} = AccessKeys.revoke_access_key(scope, key)
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='2']")
      assert has_element?(view, "#onboarding .q-step-current", "Connect it")
      assert text(view, "#onboarding-target") == "build-01 has no key yet."
      assert ways(view) == {["onboarding-enrol", "onboarding-generate"], ["onboarding-enrol"]}
    end

    test "a gateway with a used key is not a node: the box reads as before, step 1 current",
         %{conn: conn, scope: scope} do
      gateway = gateway_fixture(scope, %{name: "edge-01"})
      %{access_key: key} = node_key_fixture(scope, gateway, %{label: "edge-01"})

      {:ok, _} =
        AccessKeys.touch(key, %{last_forager_version: "v0.4.2", last_contract_version: 1})

      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='1']")
      assert has_element?(view, "#onboarding .q-step-current", "Add a machine")
      refute has_element?(view, "#onboarding .q-step-done")
      refute text(view, "#onboarding") =~ "The machine has verified with its key."
      refute text(view, "#onboarding") =~ "edge-01"
      refute has_element?(view, "#onboarding-target")
      assert has_element?(view, "#onboarding-new-node")
    end

    test "a gateway with no key is never the node to connect", %{conn: conn, scope: scope} do
      node = node_fixture(scope, %{name: "build-01"})
      gateway_fixture(scope, %{name: "edge-01"})
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='2']")
      assert text(view, "#onboarding-target") == "build-01 has no key yet."
      refute text(view, "#onboarding") =~ "edge-01"

      # Once the node holds a key, a key-less gateway brings no step 2 back.
      node_key_fixture(scope, node, %{label: "build-01"})
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='3']")
      refute has_element?(view, "#onboarding-target")
    end

    test "a key a command brought ticks step 2: it is active as it arrives", %{
      conn: conn,
      scope: scope
    } do
      pool = pool_fixture(scope, %{name: "spot-runners"})
      enrolled_key_fixture(scope, pool, %{label: "spot-a"})
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='3']")
      assert has_element?(view, "#onboarding .q-step-done", "Connect it")
      refute has_element?(view, "#onboarding-pending")
      refute text(view, "#onboarding") =~ ~r/approv/i
    end

    test "a key, unused: step 2 done, step 3 current, listening for the first post",
         %{conn: conn, scope: scope} do
      node = node_fixture(scope, %{name: "build-01"})
      node_key_fixture(scope, node, %{label: "build-01"})

      # Another node with no key does not bring step 2's ways back.
      node_fixture(scope, %{name: "build-02"})
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='3']")
      assert has_element?(view, "#onboarding .q-step-done", "Connect it")
      assert has_element?(view, "#onboarding .q-step-current", "See runs here")

      assert text(view, "#onboarding") =~
               "From the first post on, every run of that machine lands in this workspace."

      # The command is spent: the panel is the listening line alone.
      refute text(view, "#onboarding") =~ "What you ran on the machine"
      refute has_element?(view, "#onboarding-command")
      assert has_element?(view, "#onboarding-nodes", "Go to Machines")
      refute has_element?(view, "#onboarding-target")
      refute has_element?(view, "#onboarding-ways")
      refute has_element?(view, "#onboarding-members-key")
      assert has_element?(view, "#onboarding", "Listening for the first post from a machine.")
    end

    test "a key was used, no run yet: step 3 current, listening for the run", %{
      conn: conn,
      scope: scope
    } do
      node = node_fixture(scope, %{name: "build-01"})
      %{access_key: key} = node_key_fixture(scope, node, %{label: "build-01"})

      {:ok, _} =
        AccessKeys.touch(key, %{last_forager_version: "v0.4.2", last_contract_version: 1})

      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='3']")
      assert has_element?(view, "#onboarding .q-step-current", "See runs here")
      assert text(view, "#onboarding") =~ "The machine has verified with its key."
      assert text(view, "#onboarding") =~ "Listening for the first run. build-01 verified"
    end

    test "the box reads its steps again on the refresh", %{conn: conn, scope: scope} do
      view = open(conn, scope)
      assert has_element?(view, "#onboarding[data-step='1']")

      node = node_fixture(scope, %{name: "build-01"})
      send(view.pid, :refresh)
      assert has_element?(view, "#onboarding[data-step='2']")

      node_key_fixture(scope, node)
      send(view.pid, :refresh)
      assert has_element?(view, "#onboarding[data-step='3']")
    end

    test "the first run lands: step 3 ticks, the box stays with a link, and leaves on the next mount",
         %{conn: conn, scope: scope} do
      node_fixture(scope, %{name: "build-01"})
      view = open(conn, scope)
      assert has_element?(view, "#onboarding[data-step='2']")

      run = run_fixture(scope)
      event_fixture(run, 2, "run.started", started_data(), time: DateTime.utc_now())
      {:ok, _} = Projector.project(run)
      render_async(view, 5_000)

      assert has_element?(view, "#onboarding[data-step='4']")
      assert has_element?(view, "#onboarding .q-step-done", "See runs here")

      assert has_element?(
               view,
               "#onboarding-landed a[href='#{workspace_path(scope, "/runs/#{run.number}")}']",
               "Open it"
             )

      refute has_element?(view, "#onboarding", "Listening")
      assert has_element?(view, "#overview-runs strong", "1")

      view = open(conn, scope)
      refute has_element?(view, "#onboarding")
      assert has_element?(view, "#overview-runs strong", "1")
    end
  end

  describe "the nodes hidden from the reader" do
    # Without the `factory` feature, whose set-up takes the box's place
    # (`ApiaryWeb.WorkspaceLive.OverviewSetupTest`).
    setup do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      Apiary.EditionStubs.HidesNamed.put([:factory])
    end

    test "the empty workspace has no box, and says that nothing ran", %{conn: conn, scope: scope} do
      node_fixture(scope, name: "build-01")
      :ok = Apiary.EditionStubs.HidesNamed.put([:nodes, :factory])
      view = open(conn, scope)

      refute has_element?(view, "#onboarding")
      refute has_element?(view, "#onboarding-new-node")
      refute has_element?(view, "#onboarding-nodes")
      refute render(view) =~ "/machines"
      refute render(view) =~ "Send your first run"

      assert text(view, ".q-onb-after") =~ "No runs yet"
    end

    test "Get the command asked anyway reads the scope again, and says nothing", %{
      conn: conn,
      scope: scope
    } do
      node_fixture(scope, name: "build-01")
      :ok = Apiary.EditionStubs.HidesNamed.put([:factory])
      view = open(conn, scope)
      assert has_element?(view, "#onboarding-enrol")

      :ok = Apiary.EditionStubs.HidesNamed.put([:nodes, :factory])
      render_click(view, "get_command", %{})

      refute has_element?(view, "#onboarding")
      refute render(view) =~ "Only owners and admins connect a machine."
      refute render(view) =~ "Nothing was changed."
      assert Apiary.Repo.aggregate(Apiary.AccessKeys.EnrolmentCode, :count) == 0

      # Asked again, with the box gone, nothing is said either.
      render_click(view, "get_command", %{})
      refute render(view) =~ "Only owners and admins connect a machine."
    end

    test "shown again, the box is back", %{conn: conn, scope: scope} do
      :ok = Apiary.EditionStubs.HidesNamed.put([:factory])
      view = open(conn, scope)

      assert has_element?(view, "#onboarding[data-step='1']")
      assert has_element?(view, "#onboarding-new-node")
    end
  end

  describe "a workspace with no work" do
    @describetag needs: :factory

    test "says so, with one way in, and takes in what starts while it is open", ctx do
      view = open(ctx.conn, ctx.scope)

      assert has_element?(view, "#overview-empty", "No work items yet")

      assert has_element?(
               view,
               "#overview-open-backlog[href='#{workspace_path(ctx.scope, "/backlog")}']",
               "Open the Backlog"
             )

      refute has_element?(view, "#overview-lists")
      refute has_element?(view, "#overview-graphs")

      work_item = taken_in_fixture(ctx.scope)
      flush(view)

      refute has_element?(view, "#overview-empty")
      # No machine is there to run it.
      assert has_element?(view, "#overview-stopped", work_item.title)
      assert has_element?(view, "#overview-stopped", "No machine can start Explore")
    end

    test "says so still once the set-up's test passed", ctx do
      {:ok, work_item} = WorkItems.take_in_test(ctx.scope, "Hi! Where are you running?")
      refute has_element?(open(ctx.conn, ctx.scope), "#overview-empty")

      end_run!(work_item, nil)
      view = open(ctx.conn, ctx.scope)
      assert has_element?(view, "#overview-empty", "No work items yet")
      refute has_element?(view, "#overview-graphs")
      refute has_element?(view, "#nav-work_items .q-nav-count")
    end
  end

  describe "the page" do
    @describetag needs: :factory

    test "a work item moves from In progress to Waiting on you to Done as it goes, and the sidebar counts with it",
         %{conn: conn, scope: scope} do
      one_stage_process_fixture(scope)
      work_item = taken_in_fixture(scope)
      live_stage_run!(work_item)
      n = work_item.number
      view = open(conn, scope)

      assert has_element?(view, "#progress-#{n} .q-ovw-at", "Explore")
      assert has_element?(view, "#overview-waiting", "Nothing waits")
      refute has_element?(view, "#overview-stopped")

      end_run!(work_item, understood_result())
      flush(view)
      assert has_element?(view, "#waiting-#{n} .q-ovw-do", "Approve Explore")
      refute has_element?(view, "#progress-#{n}")
      assert has_element?(view, "#nav-work_items .q-nav-count", "1")

      {:ok, _} = WorkItems.confirm(scope, Apiary.Stages.at_row(Repo.reload!(work_item)), 1)
      flush(view)
      assert has_element?(view, "#done-#{n}", work_item.title)
      refute has_element?(view, "#waiting-#{n}")
      refute has_element?(view, "#nav-work_items .q-nav-count")
      assert has_element?(view, "#overview-done-days strong", "1")
    end

    test "a test work item stands in its list, marked, and the sidebar counts it", ctx do
      failed = %{state: "failed", exit_state: "failed", reason: "crashed"}
      work_item = end_run!(taken_in_fixture(ctx.scope), nil, failed)

      test!(work_item)
      view = open(ctx.conn, ctx.scope)
      assert has_element?(view, "#waiting-#{work_item.number} .q-ovw-test", "Test")
      assert has_element?(view, "#nav-work_items .q-nav-count", "1")
    end

    test "another workspace's work changes nothing here", %{conn: conn, scope: scope} do
      taken_in_fixture(scope)
      view = open(conn, scope)

      other = sign_up_fixture().scope
      started_run(other, shop())
      taken_in_fixture(other)

      refute heard?(view)
    end

    test "As a table and the measure are the reader's, and hold through a change", ctx do
      started_run(ctx.scope, shop())
      view = open(ctx.conn, ctx.scope)

      view |> element("#overview-table", "As a table") |> render_click()
      assert has_element?(view, "#overview-days-table")
      refute has_element?(view, "#overview .q-vit-day")

      started_run(ctx.scope, shop())
      flush(view)
      assert has_element?(view, "#overview-days-table tbody tr:last-child td", "2")

      view |> element("#overview-table[aria-pressed=true]", "As graphs") |> render_click()
      refute has_element?(view, "#overview-days-table")

      # What the browser kept, and what no page sends.
      render_hook(view, "table", %{"on" => true})
      assert has_element?(view, "#overview-days-table")
    end

    test "one part that can't be read says so, and the others stay", %{conn: conn, scope: scope} do
      work_item = taken_in_fixture(scope)
      live_stage_run!(work_item)
      view = open(conn, scope)
      %{socket: socket} = :sys.get_state(view.pid)

      for {part, gone, stay} <- [
            {:lists, "overview-lists", "overview-graphs"},
            {:days, "overview-cost", "progress-#{work_item.number}"},
            {:work, "overview-work", "overview-cost"}
          ] do
        {:noreply, failed} = Overview.handle_async(part, {:exit, :no_answer}, socket)
        html = failed.assigns |> Overview.render() |> rendered_to_string()

        assert html =~ ~s(id="overview-#{part}-error")
        refute html =~ ~s(id="#{gone}")
        assert html =~ ~s(id="#{stay}")
      end
    end

    test "a member reads the same page, with what waits on another left out", ctx do
      asked = explore_gate_fixture(ctx.scope)
      running = taken_in_fixture(ctx.scope)
      live_stage_run!(running)

      view = open(ctx.conn, ctx.scope)
      assert has_element?(view, "#waiting-#{asked.number}")

      view = open(as_member(ctx), ctx.scope)
      assert has_element?(view, "#overview-waiting", "Nothing waits")
      assert has_element?(view, "#progress-#{running.number}", running.title)
      assert has_element?(view, "#overview-graphs")
    end

    test "one who is not shown work items has Cost and Runs alone", %{conn: conn, scope: scope} do
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      Apiary.EditionStubs.HidesNamed.put([:factory])
      started_run(scope, shop())
      view = open(conn, scope)

      assert has_element?(view, "#overview-runs strong", "1")
      assert has_element?(view, "#overview-cost")
      refute has_element?(view, "#overview-done-days")
      refute has_element?(view, "#overview-lists")
      refute has_element?(view, "#overview-work")
    end
  end

  test "redirects to log in when signed out", %{scope: scope} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/#{scope.organisation}/#{scope.workspace}")
  end

  test "answers not found to a user who is not a member", %{scope: scope} do
    conn = log_in_user(build_conn(), Apiary.AccountsFixtures.user_fixture())
    assert conn |> get(~p"/#{scope.organisation}/#{scope.workspace}") |> html_response(404)
  end
end

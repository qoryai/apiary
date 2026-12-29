defmodule ApiaryWeb.RunLive.QueuedTest do
  # A queued run (`Apiary.Runs.Run.queued?/1`) on the Runs list and on its run page: the
  # list puts it first, newest first, with the badge Queued, its work item, its workflow
  # and who started it, its queue time and no duration; the State filter has Queued; the
  # sidebar counts it alive; the list follows a queue, a claim and an end. The page has
  # Queue run running, the steps to come, why it waits, the Workflow row, n/a for the
  # run id on the machine, no duration in its header, and becomes the page of a run a
  # pool registered at the claim, with no reload.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures, only: [walked_claim: 2, workspace_gateway!: 1]

  import Apiary.ModelKeysFixtures,
    only: [
      cooling!: 2,
      key_state!: 3,
      key_value!: 2,
      device_login: 1,
      login_tokens: 1,
      run_key!: 2
    ]

  import Apiary.NodesFixtures
  import Apiary.RunEventsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup :register_and_log_in_user

  setup %{scope: scope} do
    workspace_gateway!(scope)
    pool = pool_fixture(scope, name: "build-pool")
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{pool: pool, key: key}
  end

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  defp queue!(scope) do
    work_item = work_item_fixture(scope, %{title: "Add currency to orders"})
    {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    # With the workflow model a run waits for its harness walk, which no adapter reads here.
    :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
    {work_item, queued}
  end

  defp record(%DispatchRun{id: id}), do: Repo.one!(from r in Run, where: r.dispatch_run_id == ^id)

  # The walk of `queued` resolved from a file with the workflow explore-a-ticket.
  defp walked!(%DispatchRun{id: id}) do
    Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^id),
      set: [state: :resolved, origin: :file, workflow: "explore-a-ticket"]
    )
  end

  # The run of the queue `queued` ended with `cause` before its handover, and its record.
  defp end_before_start!(%DispatchRun{id: id}, cause) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^id),
        set: [state: :ended, end_cause: cause, result_outcome: :error]
      )

    assert [_run_id] = Dispatches.Queued.ended([id], Dispatches.now())
  end

  # The text the page shows, without its ids and links, where a row id may begin with digits.
  defp page_text(view), do: view |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

  defp text(view, selector),
    do:
      view
      |> element(selector)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
      |> squish()

  defp squish(text), do: text |> String.split() |> Enum.join(" ")

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#runs-rows > tr[id]")
    |> LazyHTML.attribute("id")
  end

  describe "the Runs list" do
    test "puts a queued run first, newest first, with Queued, its facts, its queue time and no duration",
         %{conn: conn, scope: scope} do
      {_work_item, queued} = queue!(scope)
      walked!(queued)
      run = record(queued)
      # Started after the run was queued.
      started = run_fixture(scope, %{state: "running", started_at: DateTime.utc_now()})

      view = open(conn, workspace_path(scope, "/runs"))

      assert row_ids(view) == ["run-#{run.public_id}", "run-#{started.public_id}"]
      row = "#run-#{run.public_id}"
      assert has_element?(view, "#{row} .q-st-queued", "Queued")
      assert text(view, "#{row} .q-rl-wf") == "Analyze request"
      assert text(view, "#{row} .q-rl-wi") =~ "Add currency to orders"
      assert text(view, "#{row} .q-rl-sb") != "n/a"

      assert has_element?(
               view,
               ~s(#{row} .q-rl-when time[datetime="#{DateTime.to_iso8601(run.inserted_at)}"])
             )

      assert text(view, "#{row} .q-rl-dur") =~ "n/a"
    end

    @tag needs: [:factory, :secrets]
    test "a queued run waiting on a key in cooldown has when it starts after Queued",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Team keys",
          keys: [%{value_id: "main", value: "sk-ant-queued-page-main"}]
        })

      {_work_item, queued} = queue!(scope)
      {_other, other} = queue!(scope)
      waits_on!(queued, [provider.id])
      until = DateTime.add(DateTime.utc_now(), 2, :day)
      cooling!(provider, until)

      view = open(conn, workspace_path(scope, "/runs"))

      row = "#run-#{record(queued).public_id}"

      assert text(view, "#{row} .q-st-queued .q-st-w") == "Queued"

      assert text(view, "#{row} .q-st-queued .q-st-code") ==
               "· Starts at #{ApiaryWeb.Format.week_time(until, DateTime.utc_now())}"

      # A run that waits for anything else reads Queued alone.
      other = "#run-#{record(other).public_id}"
      assert text(view, "#{other} .q-st-queued") == "Queued"
      refute has_element?(view, "#{other} .q-st-code")
    end

    @tag needs: [:factory, :secrets]
    test "a queued run waiting for a sign-in or for a new value says so after Queued, with no link",
         %{conn: conn, scope: scope} do
      {:ok, sign_ins} =
        Apiary.Connections.create_provider(scope, %{
          provider: "openai-subscription",
          name: "Team sign-ins",
          keys: [
            %{
              value_id: "main",
              value: device_login(tokens: login_tokens(tag: "queued", expires_in: 3600))
            }
          ]
        })

      login = key_value!(sign_ins, "main")

      Repo.update_all(
        from(l in Apiary.ModelKeys.Login, where: l.secret_value_id == ^login.id),
        set: [state: "sign_in_needed", sign_in_cause: "refresh_token_expired"]
      )

      {:ok, keys} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Team keys",
          keys: [%{value_id: "main", value: "sk-ant-queued-row-main"}]
        })

      # The key of a run that is handed over to a gateway, before this test's queued runs.
      key = run_key!(scope, key_value!(keys, "main"))
      {_work_item, signed_out} = queue!(scope)
      waits_on!(signed_out, [sign_ins.id])
      {_work_item, rejected} = queue!(scope)
      waits_on!(rejected, [keys.id])
      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)

      view = open(conn, workspace_path(scope, "/runs"))

      row = "#run-#{record(signed_out).public_id} .q-st-queued"
      assert text(view, "#{row} .q-st-w") == "Queued"

      assert text(view, "#{row} .q-st-code") ==
               "· Starts when Team sign-ins · dana@example.com is valid."

      row = "#run-#{record(rejected).public_id} .q-st-queued"

      assert text(view, "#{row} .q-st-code") ==
               "· Starts after Team keys · …main has a new value."

      refute has_element?(view, "#runs-rows .q-st-code a")
    end

    test "a run that continues a stopped run has when it starts until it is claimed",
         %{conn: conn, scope: scope} = ctx do
      {_stopped_item, stopped} = queue!(scope)
      {_work_item, queued} = queue!(scope)
      until = DateTime.add(DateTime.utc_now(), 2, :day)

      wait_until = fn until ->
        {1, _rows} =
          Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
            set: [continues_id: stopped.id, report_wait_until: until]
          )
      end

      wait_until.(until)
      view = open(conn, workspace_path(scope, "/runs"))
      row = "#run-#{record(queued).public_id}"

      assert text(view, "#{row} .q-st-queued .q-st-code") ==
               "· Starts at #{ApiaryWeb.Format.week_time(until, DateTime.utc_now())}"

      # The wait is over, and the pool claims both runs: the row no longer says a start.
      wait_until.(DateTime.add(DateTime.utc_now(), -1, :second))
      assert {:ok, %{run: %{id: first}}} = walked_claim(ctx.key, Dispatches.now())
      assert first == stopped.id
      assert {:ok, %{run: %{id: second}}} = walked_claim(ctx.key, Dispatches.now())
      assert second == queued.id

      assert eventually(fn -> not has_element?(view, "#{row} .q-st-queued") end)
      refute has_element?(view, "#{row} .q-st-code")
    end

    test "the State filter has Queued, and state:queued lists queued runs alone",
         %{conn: conn, scope: scope} do
      {_work_item, queued} = queue!(scope)
      run = record(queued)
      pending = run_fixture(scope, %{state: "pending"})

      view = open(conn, workspace_path(scope, "/runs?state=queued"))
      assert row_ids(view) == ["run-#{run.public_id}"]

      view = open(conn, workspace_path(scope, "/runs?state=pending"))
      assert row_ids(view) == ["run-#{pending.public_id}"]

      view = open(conn, workspace_path(scope, "/runs"))
      assert render(view) =~ ~s(value="queued")
    end

    test "the sidebar counts a queued run alive", %{conn: conn, scope: scope} do
      queue!(scope)
      view = open(conn, workspace_path(scope, "/runs"))
      assert text(view, "#nav-runs-alive") == "1"
    end

    test "follows a queue, a claim and an end while it waits",
         %{conn: conn, scope: scope} = ctx do
      {_first_item, first} = queue!(scope)
      first_run = record(first)
      {second_item, second} = queue!(scope)
      second_run = record(second)

      view = open(conn, workspace_path(scope, "/runs"))
      assert row_ids(view) == ["run-#{second_run.public_id}", "run-#{first_run.public_id}"]

      # A run queued after the page was read is a new run, as any run is.
      queue!(scope)
      assert eventually(fn -> has_element?(view, "#runs-new", "1 new run") end)

      assert {:ok, %{run: %{id: id}}} = walked_claim(ctx.key, Dispatches.now())
      assert id == first.id

      assert eventually(fn ->
               not has_element?(view, "#run-#{first_run.public_id} .q-st-queued") and
                 has_element?(view, "#run-#{second_run.public_id} .q-st-queued")
             end)

      assert {:ok, _undone} =
               Apiary.WorkItems.undo(
                 scope,
                 Apiary.Stages.at_row(Repo.get!(WorkItem, second_item.id))
               )

      assert eventually(fn ->
               has_element?(view, "#run-#{second_run.public_id} .q-st-cancelled")
             end)
    end
  end

  describe "the runs list's read of the queue" do
    # The queries of `pid` that read the queued runs (`Apiary.Runs.queued_or/2`), sent to
    # the test as they run.
    defp count_queue_reads(pid) do
      test = self()
      id = "queue-reads-#{inspect(make_ref())}"

      :ok =
        :telemetry.attach(
          id,
          [:apiary, :repo, :query],
          fn _event, _measurements, metadata, _config ->
            if self() == pid and metadata.source == "runs" and
                 metadata.query =~ ~r/"registered_at" IS NULL.*"id" = ANY/s,
               do: send(test, :queue_read)
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(id) end)
    end

    defp queue_reads(count \\ 0) do
      receive do
        :queue_read -> queue_reads(count + 1)
      after
        0 -> count
      end
    end

    test "several changes of the queue in one window cost one read", %{conn: conn, scope: scope} do
      {_work_item, queued} = queue!(scope)
      run = record(queued)
      view = open(conn, workspace_path(scope, "/runs"))
      count_queue_reads(view.pid)

      # The first change is read at once and opens the window; the next five wait for
      # its end, and are read together then.
      for _change <- 1..6, do: send(view.pid, {Apiary.Dispatches, :changed})
      _rendered = render(view)
      assert queue_reads() == 1

      assert eventually(fn -> queue_reads() == 1 end)
      assert has_element?(view, "#run-#{run.public_id} .q-st-queued")
    end
  end

  describe "the run page" do
    # A build pushes to the registry.
    @tag needs: [:factory, :registry]
    test "of a run held on the run that builds its target's environment image links that run",
         %{conn: conn, scope: scope, key: key} do
      build = Apiary.DispatchedRunsFixtures.build_handed_over!(scope, key)
      work_item = Apiary.DispatchedRunsFixtures.target_work_item!(scope, build.collection)
      :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
      held = Repo.one!(from r in DispatchRun, where: r.work_item_id == ^work_item.id)

      view = open(conn, workspace_path(scope, "/runs/#{record(held).number}"))
      number = "#" <> Integer.to_string(build.run.number)

      assert text(view, "#prepare-machine-why") ==
               "Waiting for the environment image: run #{number} is building it."

      path = workspace_path(scope, "/runs/#{build.run.number}")
      assert has_element?(view, ~s{#prepare-machine-why a[href="#{path}"]}, number)
    end

    test "has Queue run running, the steps to come, why it waits and the Details of a queued run",
         %{conn: conn, scope: scope} do
      {_work_item, queued} = queue!(scope)
      walked!(queued)
      run = record(queued)

      view = open(conn, workspace_path(scope, "/runs/#{run.number}"))

      assert text(view, "#prepare-machine-h") =~ "Run · Queued"
      assert has_element?(view, "#prepare-machine-queue[data-state=running]")

      for key <- ~w(request start prepare run-start session run-stop remove),
          do: assert(has_element?(view, "#prepare-machine-#{key}[data-state=not_run]"))

      assert text(view, "#prepare-machine-why") == "Waiting for build-pool to run it."
      assert has_element?(view, "#run-state", "Queued")
      refute has_element?(view, "#run-duration-line")
      assert text(view, "#rail-workflow") == "Analyze request"
      assert text(view, "#rail-process") == "Version 1"
      assert text(view, "#rail-machine-type") == "Standard standard"
      # A queued run has no image yet: no Image row.
      refute has_element?(view, "#run-image-row")
      assert text(view, "#run-node-run-id") == "n/a"
      # The list of steps is the run's one list: no empty list under it.
      refute render(view) =~ "Waiting for the run to start"
      refute render(view) =~ "Forager has pinged"
    end

    test "shows no image for a queued run on a type that is not the default, or on a key no type has",
         %{conn: conn, scope: scope} do
      {_work_item, queued} = queue!(scope)
      walked!(queued)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [machine_type: "browser"]
        )

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))
      assert text(view, "#rail-machine-type") =~ "browser"
      refute has_element?(view, "#run-image-row")

      {_work_item, unknown} = queue!(scope)
      walked!(unknown)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^unknown.id),
          set: [machine_type: "no-such-type"]
        )

      view = open(conn, workspace_path(scope, "/runs/#{record(unknown).number}"))
      refute has_element?(view, "#run-image-row")
    end

    test "a run that ended while it waited has no run id on a machine", %{
      conn: conn,
      scope: scope
    } do
      {work_item, queued} = queue!(scope)

      assert {:ok, _undone} =
               Apiary.WorkItems.undo(
                 scope,
                 Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
               )

      run = record(queued)
      assert run.state == "cancelled"

      view = open(conn, workspace_path(scope, "/runs/#{run.number}"))
      assert text(view, "#run-node-run-id") == "n/a"
    end

    test "a run whose harness could not be read did not start, with the cause and the fix of its work item's page",
         %{conn: conn, scope: scope} do
      {work_item, queued} = queue!(scope)
      run = record(queued)
      view = open(conn, workspace_path(scope, "/runs/#{run.number}"))

      Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^queued.id),
        set: [
          state: :failed,
          origin: nil,
          failure: "scp_form",
          failed_source: "git@git.example.com:acme/harness"
        ]
      )

      end_before_start!(queued, :harness_unresolved)
      Dispatches.broadcast([scope.workspace.id])

      cause =
        "Qory Apiary could not read the harness git@git.example.com:acme/harness (its address isn't https)."

      fix =
        "Owners and admins of #{scope.workspace.name} write it as an https address on the set-up step Harness."

      # The page that was open follows, and one opened now shows the same.
      assert eventually(fn -> has_element?(view, "#run-why") end)

      for view <- [view, open(conn, workspace_path(scope, "/runs/#{run.number}"))] do
        assert text(view, "#run-state") == "Failed"
        assert text(view, "#run-reason") == "The run did not start."
        assert text(view, "#rail-reason") == "The run did not start."
        assert text(view, "#run-why") == "How it ended#{cause} #{fix}"
        refute page_text(view) =~ ~r/harness.unresolved/
      end

      dispatch_run = Repo.get!(DispatchRun, queued.id)
      assert Apiary.Stages.StopCause.parts(dispatch_run, work_item) == {cause, fix}

      # A scope of another workspace reads nothing of it.
      other = %{
        scope
        | workspace: Apiary.OrganisationsFixtures.workspace_fixture(scope.organisation)
      }

      assert Apiary.Runs.Preparation.not_started(other, record(queued)) == nil

      # The Runs list's preview.
      list = open(conn, workspace_path(scope, "/runs"))
      refute page_text(list) =~ ~r/harness.unresolved/
    end

    test "a run that ended at its claim for another fault has its cause too",
         %{conn: conn, scope: scope} do
      {_work_item, queued} = queue!(scope)
      end_before_start!(queued, :key_gone)

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))
      assert text(view, "#run-reason") == "The run did not start."

      assert text(view, "#run-why") =~
               "How it endedThe stage did not start, because the chosen model provider has no key. Owners and admins of"
    end

    test "shows that a second run waits behind the first, and updates when the first is claimed",
         %{conn: conn, scope: scope} = ctx do
      queue!(scope)
      {_work_item, second} = queue!(scope)
      run = record(second)

      view = open(conn, workspace_path(scope, "/runs/#{run.number}"))

      assert text(view, "#prepare-machine-why") ==
               "Waiting for a machine: 1 run was queued before this one."

      assert {:ok, %{run: %DispatchRun{}}} = walked_claim(ctx.key, Dispatches.now())

      assert eventually(fn ->
               text(view, "#prepare-machine-why") == "Waiting for build-pool to run it."
             end)
    end

    test "says a run waits for the running run that writes its place, and updates when it ends",
         %{conn: conn, scope: scope, key: key} do
      {work_item, first} = queue!(scope)
      Apiary.DispatchedRunsFixtures.walk_resolved!(first, access_level: :write)
      handed = Apiary.DispatchedRunsFixtures.handed_over(scope, key, first, %{})

      {:ok, second} = Repo.transact(fn -> Dispatches.queue(work_item, 2) end)
      Apiary.DispatchedRunsFixtures.walk_resolved!(second, access_level: :write)

      view = open(conn, workspace_path(scope, "/runs/#{record(second).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Waiting for run ##{record(first).number} to end."

      # The running run is lost at its backstop: it ends, and the queue tells the page.
      lost_at = DateTime.add(handed.run.backstop_at, 1, :microsecond)
      assert [%Run{state: "lost"}] = Apiary.Runs.Liveness.check(lost_at)

      assert eventually(fn ->
               text(view, "#prepare-machine-why") == "Waiting for build-pool to run it."
             end)
    end

    @tag needs: [:factory, :secrets]
    test "says when a run starts while every key of its provider is in cooldown",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Team keys",
          keys: [%{value_id: "main", value: "sk-ant-queued-page-main"}]
        })

      {:ok, _choice} =
        Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: provider.public_id})

      {_work_item, queued} = queue!(scope)
      now = DateTime.utc_now()
      until = DateTime.add(now, 2, :day)
      cooling!(provider, until)

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      # The weekday and the clock, as a key's row on Model provider keys has them.
      assert text(view, "#prepare-machine-why") ==
               "Starts at #{ApiaryWeb.Format.week_time(until, now)}"
    end

    # The provider rejected the value of `spare` of `provider`, in a run handed over to a
    # gateway before the test's queued run.
    defp rejected_spare!(scope, provider) do
      key = run_key!(scope, key_value!(provider, "spare"))
      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)
      now
    end

    # The queued run waits on the providers `ids`.
    defp waits_on!(queued, ids) do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [model_provider_ids: ids]
        )
    end

    test "says which member has its work item, on its page and in the list", %{
      conn: conn,
      scope: scope
    } do
      {work_item, queued} = queue!(scope)
      Apiary.MemberRunsFixtures.with_member!(work_item, scope.user)
      other = Apiary.OrganisationsFixtures.member_fixture(scope).user

      # The member reads "With you".
      for {conn, with_member} <- [
            {conn, "With you"},
            {log_in_user(build_conn(), other),
             "With #{Apiary.Accounts.User.short_name(scope.user.email)}"}
          ] do
        view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))
        assert text(view, "#prepare-machine-why") == with_member

        list = open(conn, workspace_path(scope, "/runs"))
        assert render(list) =~ "Queued"
        assert render(list) =~ with_member
      end
    end

    test "becomes the page of the run once a member takes it: running, with no machine", %{
      conn: conn,
      scope: scope
    } do
      {work_item, queued} = queue!(scope)
      path = workspace_path(scope, "/runs/#{record(queued).number}")
      view = open(conn, path)

      %{run: run} =
        Apiary.MemberRunsFixtures.member_run_fixture(
          scope,
          [work_item: work_item, queued: queued],
          inserted_at: DateTime.add(DateTime.utc_now(), -2, :day)
        )

      Apiary.Runs.broadcast_changed(run)
      _ = render(view)
      render_async(view)

      assert text(view, "#run-tab-timeline") =~ "Steps"
      refute has_element?(view, "#run-node-run-id")
      refute render(view) =~ "No heartbeat"
      refute render(view) =~ "Forager has pinged"
      # Nothing says that the run is alive between two calls of the member's program.
      refute render(view) =~ "Alive"
      # Its clock runs from the take, a minute ago, not from when it was queued.
      assert text(view, "#rail-duration") =~ ~r/^1 m \d\d s/
      list = open(conn, workspace_path(scope, "/runs"))
      assert render(list) =~ ~r/>1 m \d\d s</
      refute has_element?(view, "#prepare-machine-why")

      # It is on no machine, so no machine type finds it.
      link = "a[href$='/runs/#{run.number}']"
      assert conn |> open(workspace_path(scope, "/runs")) |> has_element?(link)
      type = Repo.get!(DispatchRun, queued.id).machine_type
      list = open(conn, workspace_path(scope, "/runs?machine_type=#{type}"))
      refute has_element?(list, link)
    end

    test "a run that continues a paused run says when it starts in the header too, with no label",
         %{conn: conn, scope: scope} do
      {_paused_item, paused} = queue!(scope)
      {_work_item, queued} = queue!(scope)
      until = DateTime.add(DateTime.utc_now(), 600, :second)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [continues_id: paused.id, report_wait_until: until]
        )

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))
      starts = "Starts at #{ApiaryWeb.Format.week_time(until, DateTime.utc_now())}"

      assert text(view, "#prepare-machine-why") == starts
      assert text(view, "#run-waits") == starts
      refute has_element?(view, "#run-waits", "Why it waits")
    end

    @tag needs: [:factory, :secrets]
    test "says when a run starts while each key of its provider is in cooldown or needs a new key",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Team keys",
          keys: [
            %{value_id: "main", value: "sk-ant-queued-page-main"},
            %{value_id: "spare", value: "sk-ant-queued-page-spare"}
          ]
        })

      now = rejected_spare!(scope, provider)
      {_work_item, queued} = queue!(scope)
      until = DateTime.add(DateTime.utc_now(), 2, :day)
      key_state!(provider, "main", until: until)
      waits_on!(queued, [provider.id])

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts at #{ApiaryWeb.Format.week_time(until, now)}"
    end

    @tag needs: [:factory, :secrets]
    test "says when a run with the keys of two providers starts, a key in cooldown or needing a new key",
         %{conn: conn, scope: scope} do
      {:ok, first} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Team keys",
          keys: [%{value_id: "main", value: "sk-ant-queued-page-main"}]
        })

      {:ok, second} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Spare keys",
          keys: [
            %{value_id: "main", value: "sk-ant-queued-page-other-main"},
            %{value_id: "spare", value: "sk-ant-queued-page-spare"}
          ]
        })

      now = rejected_spare!(scope, second)
      {_work_item, queued} = queue!(scope)
      until = DateTime.add(DateTime.utc_now(), 2, :day)
      cooling!(first, until)
      key_state!(second, "main", until: until)
      waits_on!(queued, [first.id, second.id])

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts at #{ApiaryWeb.Format.week_time(until, now)}"
    end

    # A provider of another organisation than the run's, left from when an operator
    # managed whole organisations.
    @tag needs: [:factory, :secrets]
    test "says a run starts after a sign-in: a new one is needed, or a refresh runs",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "openai-subscription",
          name: "Team sign-ins",
          keys: [
            %{
              value_id: "main",
              value: device_login(tokens: login_tokens(tag: "queued", expires_in: 3600))
            }
          ]
        })

      {:ok, _choice} =
        Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
          provider: provider.public_id,
          runtime: "codex",
          model: "gpt-6-sol"
        })

      value = key_value!(provider, "main")
      {_work_item, queued} = queue!(scope)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [model_provider_ids: [provider.id]]
        )

      login = from(l in Apiary.ModelKeys.Login, where: l.secret_value_id == ^value.id)

      Repo.update_all(login,
        set: [state: "sign_in_needed", sign_in_cause: "refresh_token_expired"]
      )

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))
      identity = "Team sign-ins · dana@example.com"

      # The key's identity line is the link to its page, at the key's row id.
      edit =
        ~p"/#{scope.organisation}/settings/model-providers/#{provider.public_id}/keys/#{value.id}/edit"

      assert text(view, "#prepare-machine-why") ==
               "Starts when #{identity} is valid."

      assert has_element?(view, ~s{#prepare-machine-why a[href="#{edit}"]}, identity)
      refute page_text(view) =~ ~r/\bkey-\d+\b/

      # A refresh that returned no account id leaves the same line: the row says it.
      Repo.update_all(login, set: [sign_in_cause: "no_account"])
      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts when #{identity} is valid."

      # A sign-in with no email has the account line, "acct-fixture-queued" ending in "eued".
      Repo.update_all(login, set: [email: nil])
      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts when Team sign-ins · account …eued is valid."

      Repo.update_all(login, set: [email: "dana@example.com"])

      now = DateTime.utc_now()

      Repo.update_all(login,
        set: [
          state: "signed_in",
          sign_in_cause: nil,
          signed_in_at: DateTime.add(now, -3600),
          access_expires_at: DateTime.add(now, 600),
          lease_id: Ecto.UUID.generate(),
          lease_until: DateTime.add(now, 30)
        ]
      )

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts when #{identity} is valid."

      assert has_element?(view, ~s{#prepare-machine-why a[href="#{edit}"]}, identity)
    end

    @tag needs: [:factory, :secrets]
    test "says a run starts after a new value when every key was rejected, and links to the key",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          keys: [%{value_id: "main", value: "sk-ant-queued-page-main"}]
        })

      # The key of a run that is handed over to a gateway, before this test's queued run.
      value = key_value!(provider, "main")
      key = run_key!(scope, value)

      {:ok, _choice} =
        Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: provider.public_id})

      {_work_item, queued} = queue!(scope)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [model_provider_ids: [provider.id]]
        )

      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      identity = "#{provider.name} · …main"

      assert text(view, "#prepare-machine-why") ==
               "Starts after #{identity} has a new value."

      edit =
        ~p"/#{scope.organisation}/settings/model-providers/#{provider.public_id}/keys/#{value.id}/edit"

      assert has_element?(view, ~s{#prepare-machine-why a[href="#{edit}"]}, identity)
      refute page_text(view) =~ ~r/\bkey-\d+\b/
    end

    @tag needs: [:factory, :secrets]
    test "names a key with a name by it in the line, as the link to the key",
         %{conn: conn, scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          keys: [%{value_id: "main", value: "sk-ant-queued-page-main"}]
        })

      value = key_value!(provider, "main")

      Repo.update_all(from(v in Apiary.Secrets.Value, where: v.id == ^value.id),
        set: [label: "Night runs"]
      )

      key = run_key!(scope, value)

      {:ok, _choice} =
        Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{provider: provider.public_id})

      {_work_item, queued} = queue!(scope)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [model_provider_ids: [provider.id]]
        )

      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts after Night runs has a new value."

      edit =
        ~p"/#{scope.organisation}/settings/model-providers/#{provider.public_id}/keys/#{value.id}/edit"

      assert has_element?(view, ~s{#prepare-machine-why a[href="#{edit}"]}, "Night runs")
    end

    @tag needs: [:factory, :secrets]
    test "says when a run starts, without the name of another organisation's provider",
         %{conn: conn, scope: scope} do
      %{scope: other} = Apiary.OrganisationsFixtures.sign_up_fixture()

      {:ok, theirs} =
        Apiary.Connections.create_provider(other, %{
          provider: "anthropic",
          name: "Other keys",
          keys: [%{value_id: "main", value: "sk-ant-queued-page-other"}]
        })

      {_work_item, queued} = queue!(scope)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
          set: [model_provider_ids: [theirs.id]]
        )

      now = DateTime.utc_now()
      until = DateTime.add(now, 2, :day)
      cooling!(theirs, until)

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts at #{ApiaryWeb.Format.week_time(until, now)}"
    end

    @tag needs: [:factory, :secrets]
    test "does not say that a key of another organisation needs a new key",
         %{conn: conn, scope: scope} do
      %{scope: other} = Apiary.OrganisationsFixtures.sign_up_fixture()

      {:ok, theirs} =
        Apiary.Connections.create_provider(other, %{
          provider: "anthropic",
          name: "Other keys",
          keys: [
            %{value_id: "main", value: "sk-ant-queued-page-other-main"},
            %{value_id: "spare", value: "sk-ant-queued-page-other-spare"}
          ]
        })

      now = rejected_spare!(other, theirs)
      {_work_item, queued} = queue!(scope)
      until = DateTime.add(now, 2, :day)
      key_state!(theirs, "main", until: until)
      waits_on!(queued, [theirs.id])

      view = open(conn, workspace_path(scope, "/runs/#{record(queued).number}"))

      assert text(view, "#prepare-machine-why") ==
               "Starts at #{ApiaryWeb.Format.week_time(until, now)}"
    end

    test "becomes the page of a registered run at the claim, with no reload",
         %{conn: conn, scope: scope} = ctx do
      {_work_item, queued} = queue!(scope)
      run = record(queued)
      view = open(conn, workspace_path(scope, "/runs/#{run.number}"))
      assert has_element?(view, "#run-state", "Queued")

      assert {:ok, %{registered: registered}} = walked_claim(ctx.key, Dispatches.now())
      assert registered.id == run.id

      assert eventually(fn ->
               not has_element?(view, "#run-state", "Queued") and
                 not has_element?(view, "#prepare-machine-why") and
                 text(view, "#run-node-run-id") == queued.run_id
             end)
    end
  end

  # Renders until `check` holds, for the broadcasts that reach the view after the test's
  # write: at most 50 tries, 20 ms apart.
  defp eventually(check, tries \\ 50)
  defp eventually(check, 0), do: check.()

  defp eventually(check, tries) do
    if check.() do
      true
    else
      Process.sleep(20)
      eventually(check, tries - 1)
    end
  end
end

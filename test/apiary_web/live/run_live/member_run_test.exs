defmodule ApiaryWeb.RunLive.MemberRunTest do
  # A run that a member has or had in a program on their computer
  # (`Apiary.Runs.Run.member?/1`), on its page and in the Runs list, for another member and
  # for the one who has it: who it is with, its Steps from what the program sent, and
  # nothing of a machine; after its end, after a hand back and with a deleted account; and
  # a machine's run as it was. Not async: the stubs of the run API are the whole node's
  # (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.MemberRunsFixtures
  import Apiary.OrganisationsFixtures
  import ApiaryWeb.MemberCalls

  alias Apiary.Accounts.User
  alias Apiary.Dispatches.MemberRun
  alias Apiary.{Repo, Runs}
  alias Apiary.Runs.{Filters, PushedCommit, Run}

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @passed %{"verdict" => "passed"}

  setup {Apiary.DataCase, :without_registry}
  setup :register_and_log_in_user

  # The reader owns the workspace; `sam` is another member of it, who has the run.
  setup %{scope: scope} do
    :ok = ApiaryWeb.RunApiStubs.install()
    %{scope: sam} = member_fixture(scope)
    %{sam: sam, name: User.short_name(sam.user.email), key: login(sam)}
  end

  defp runs(scope, path \\ ""), do: ~p"/#{scope.organisation}/#{scope.workspace}/runs" <> path

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  defp texts(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  # The run of the stage Build that sam took: two sessions of one run.
  defp taken!(ctx) do
    %{work_item: work_item, targets: [target]} = in_targets!(ctx.scope, ["acme/shop"])
    assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)
    run = Repo.get_by!(Run, node_run_id: run_id)
    %{work_item: work_item, target: target, run_id: run_id, run: run}
  end

  defp pushed!(ctx, run_id, target, commit, session, commits \\ nil) do
    place = Map.put(write_place(run_id), "commit", commit)
    place = if commits, do: Map.put(place, "commits", commits), else: place
    body = %{"repositories" => [Map.merge(address(target), place)]}
    assert run_post(ctx, run_id, "/pushed-commits", body, session).status == 204
  end

  # The time of day that `at` is shown as in a step's row.
  defp time(at), do: ApiaryWeb.Format.time(at, seconds: true)

  defp steps(view), do: texts(view, "#member-steps .q-prep-name")
  defp items(view, step), do: texts(view, "#member-step-#{step} .q-ti .q-b")

  # What a page says of a machine, which such a run has none of.
  defp refute_machine(view) do
    refute has_element?(view, "#run-menu")
    refute has_element?(view, "#run-tab-terminal")
    refute has_element?(view, "#run-tab-connections")
    refute has_element?(view, "#run-host")
    refute has_element?(view, "#run-target")
    refute has_element?(view, "#run-behind")
    refute has_element?(view, "#toggle-connections")
    refute has_element?(view, "#live-end")

    assert texts(view, "#run-details dt") ==
             ["State", "With", "Started", "Duration", "Runtime", "Process", "Run id"]

    refute render(view) =~ "n/a"
  end

  describe "the page of a running run" do
    test "another member sees who has it, and each workflow with what it pushed", ctx do
      %{run: run, run_id: run_id, target: target} = taken!(ctx)
      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))

      assert texts(view, "#run-with") == ["With #{ctx.name}"]
      assert texts(view, "#rail-with") == [ctx.name]
      assert texts(view, "#run-runtime") == ["claude"]
      assert texts(view, "#run-tab-timeline") == ["Steps 1"]
      assert texts(view, "#member-steps-h") == ["Run · Running"]
      assert steps(view) == ["plan-the-build"]
      assert texts(view, "#run-about-kind") == ["plan-the-build"]
      assert items(view, 1) == []
      refute has_element?(view, "#run-cancel")
      refute_machine(view)

      # The next session and a commit reach the open page.
      assert %{"session" => 2} = session_ends!(ctx, run_id, 1, @passed)
      pushed!(ctx, run_id, target, "3f9c2ab" <> String.duplicate("0", 33), 2)
      send(view.pid, :quiet_tick)
      render_async(view)

      assert steps(view) == ["plan-the-build", "implement-changes"]
      assert texts(view, "#run-about-kind") == ["implement-changes"]
      assert texts(view, "#run-tab-timeline") == ["Steps 2"]
      assert has_element?(view, "#member-step-1[data-state=succeeded]")
      assert has_element?(view, "#member-step-2[data-state=running]")
      refute has_element?(view, "#member-step-2-clock")

      [%{at: at}] = PushedCommit.of_run(run)
      assert ["Pushedverdict/main version 2" <> _time] = items(view, 1)
      assert items(view, 2) == ["Committed3f9c2ab#{time(at)}"]
      refute_machine(view)
    end

    test "each commit of a push has its subject and its time, in git's order", ctx do
      %{run: run, run_id: run_id, target: target} = taken!(ctx)
      last = "3f9c2ab" <> String.duplicate("0", 33)
      from = DateTime.truncate(run.started_at, :second)

      # The second commit is older than the first, as a rebase leaves it.
      commits =
        for {commit, subject, seconds} <- [
              {String.duplicate("a", 40), "Write the booking list as CSV", 7},
              {String.duplicate("b", 40), "<b>Read</b> https://example.com/a \u202Enow", -90},
              {last, "", 5}
            ] do
          time = DateTime.add(from, seconds)
          %{"commit" => commit, "subject" => subject, "time" => DateTime.to_iso8601(time)}
        end

      pushed!(ctx, run_id, target, last, 1, commits)
      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))

      assert items(view, 1) == [
               "CommittedaaaaaaaWrite the booking list as CSV#{time(DateTime.add(from, 7))}",
               "Committedbbbbbbb<b>Read</b> https://example.com/a now#{time(DateTime.add(from, -90))}",
               "Committed3f9c2ab#{time(DateTime.add(from, 5))}"
             ]

      refute has_element?(view, "#member-steps .q-ti a")
      refute has_element?(view, "#member-steps .q-ti b")
    end

    test "the member who has it sees the same page, with you", ctx do
      %{run: run} = taken!(ctx)
      conn = log_in_user(build_conn(), ctx.sam.user)
      view = open(conn, runs(ctx.sam, "/#{run.number}"))

      assert texts(view, "#run-with") == ["With you"]
      assert texts(view, "#rail-with") == [ctx.name]
      assert steps(view) == ["plan-the-build"]
      refute_machine(view)
    end

    test "Terminal and Network access are addresses that do not exist", ctx do
      %{run: run} = taken!(ctx)

      for tab <- ["terminal", "network"] do
        assert_raise ApiaryWeb.NotFound, fn ->
          live(ctx.conn, runs(ctx.scope, "/#{run.number}/#{tab}"))
        end
      end
    end

    test "an open Network access of the queued run leads to Steps once a member takes it", ctx do
      %{work_item: work_item, runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])
      %{number: number} = record(queued)
      view = open(ctx.conn, runs(ctx.scope, "/#{number}/network"))

      assert %{"run" => _run} = ctx |> take(work_item) |> signed!(200)
      send(view.pid, {Apiary.Dispatches, :changed})
      assert_patch(view, runs(ctx.scope, "/#{number}"))
      assert steps(view) == ["plan-the-build"]
    end

    test "a workspace that does not work on code shows no commit", ctx do
      %{run: run, run_id: run_id, target: target} = taken!(ctx)
      pushed!(ctx, run_id, target, String.duplicate("c", 40), 1)

      _scope = with_domain(ctx.scope, Apiary.Lingo.Domain.Example.name())

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert steps(view) == ["plan-the-build"]
      refute render(view) =~ "Committed"
    end
  end

  describe "the page of a run that ended" do
    test "its result is the last row of its last workflow", ctx do
      %{run: run, run_id: run_id} = taken!(ctx)
      session_ends!(ctx, run_id, 1, @passed)
      session_ends!(ctx, run_id, 2, @passed)
      assert run_post(ctx, run_id, "/end", %{}, 2).status == 204

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      run = Repo.get!(Run, run.id)

      assert texts(view, "#run-with") == ["With #{ctx.name}"]
      assert texts(view, "#member-steps-h") == ["Run · Completed"]
      assert steps(view) == ["plan-the-build", "implement-changes"]
      assert texts(view, "#run-about-kind") == ["implement-changes"]
      assert ["Pushedverdict/main version 2" <> _time] = items(view, 1)
      assert ["Pushedverdict/main version 3" <> _time, result] = items(view, 2)
      assert result == "Result success #{time(run.exited_at)}"
      refute_machine(view)
    end

    test "a run that failed says so", ctx do
      %{run: run, run_id: run_id} = taken!(ctx)
      end_of_run = %{"state" => "failed"}
      assert run_post(ctx, run_id, "/end", end_of_run).status == 204

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      run = Repo.get!(Run, run.id)
      assert has_element?(view, "#member-step-1[data-state=failed]")
      assert items(view, 1) == ["Result failed #{time(run.exited_at)}"]
      refute_machine(view)
    end

    test "one that the member handed back has no result", ctx do
      %{work_item: work_item, run: run} = taken!(ctx)
      back = %{"version" => 1, "time" => body_time()}
      path = "/v1/work-items/#{work_item.public_id}/hand-back"
      assert member_post(ctx, path, back).status == 204

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert texts(view, "#run-with") == ["With #{ctx.name}"]
      assert texts(view, "#member-steps-h") == ["Run · Cancelled"]
      assert has_element?(view, "#member-step-1[data-state=cancelled]")
      assert items(view, 1) == []
      refute_machine(view)
    end

    test "a deleted account is a former member", ctx do
      %{run: run} = taken!(ctx)
      {:ok, _deleted} = Apiary.Accounts.delete_user(ctx.sam.user)

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert texts(view, "#run-with") == ["With Former member"]
      assert texts(view, "#rail-with") == ["Former member"]
      refute render(view) =~ ctx.name
    end

    test "a row with no account left is a former member's too, with its one workflow", ctx do
      %{run: run} =
        member_run_fixture(ctx.sam, [], %{runtime: "claude", member_id: nil})

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert texts(view, "#run-with") == ["With Former member"]
      assert [_workflow] = steps(view)
      assert texts(open(ctx.conn, runs(ctx.scope)), "#run-#{run.public_id}") != []
    end
  end

  describe "the workflow of a run" do
    # What the Runs page, its Filter menu and `GET /v1/runs` have of `run`, the only one of
    # its workspace that a member has: the workflow shown, and that each of `ran` finds it once.
    defp assert_workflow(ctx, run, shown, ran) do
      row = "#run-#{run.public_id}"
      shows = &texts(&1, "#{row} .q-rl-wf-name")
      assert shows.(open(ctx.conn, runs(ctx.scope))) == [shown]

      options = Runs.run_facets(ctx.scope, Filters.parse(%{}, :runs)).workflow.options

      for workflow <- ["plan-the-build", "implement-changes"] do
        view = open(ctx.conn, runs(ctx.scope, "?workflow=#{workflow}"))
        {:ok, %{"runs" => found}} = Runs.list_instance_runs("workflow=#{workflow}")

        if workflow in ran do
          assert shows.(view) == [shown]
          assert {workflow, workflow, 1} in options
          assert [%{"workflow" => ^shown}] = found
        else
          refute has_element?(view, row)
          refute List.keymember?(options, workflow, 1)
          assert found == []
        end
      end
    end

    test "is the one that runs now, or ran last, and each it ran finds it", ctx do
      %{run: run, run_id: run_id} = taken!(ctx)
      assert_workflow(ctx, run, "plan-the-build", ["plan-the-build"])

      session_ends!(ctx, run_id, 1, @passed)
      both = ["plan-the-build", "implement-changes"]
      assert_workflow(ctx, run, "implement-changes", both)

      session_ends!(ctx, run_id, 2, @passed)
      assert run_post(ctx, run_id, "/end", %{}, 2).status == 204
      assert_workflow(ctx, run, "implement-changes", both)
    end

    test "of a run of one workflow is that one", ctx do
      %{work_item: work_item} = in_targets!(ctx.scope, ["acme/shop"], %{"shared_run" => false})
      assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)
      run = Repo.get_by!(Run, node_run_id: run_id)

      assert_workflow(ctx, run, "plan-the-build", ["plan-the-build"])
      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert texts(view, "#run-about-kind") == ["plan-the-build"]
      assert steps(view) == ["plan-the-build"]
    end
  end

  describe "the Runs list" do
    test "says who has or had a run of the process, and not the workspace's process", ctx do
      %{run: run, run_id: run_id} = taken!(ctx)
      row = "#run-#{run.public_id}"

      list = open(ctx.conn, runs(ctx.scope))
      assert [words] = texts(list, row)
      assert words =~ "With #{ctx.name}"
      refute words =~ "The workspace's process"

      # The member reads "With you", in the preview too.
      list = open(log_in_user(build_conn(), ctx.sam.user), runs(ctx.sam, "?run=#{run.number}"))
      assert [words] = texts(list, row)
      assert words =~ "With you"
      refute words =~ ctx.name
      render_hook(list, "viewport", %{"wide" => true})
      render_async(list)
      assert "With you" in texts(list, "#runs-preview .q-pv-m > span")

      session_ends!(ctx, run_id, 1, @passed)
      session_ends!(ctx, run_id, 2, @passed)
      assert run_post(ctx, run_id, "/end", %{}, 2).status == 204
      assert [words] = texts(open(ctx.conn, runs(ctx.scope)), row)
      assert words =~ "With #{ctx.name}"

      {:ok, _deleted} = Apiary.Accounts.delete_user(ctx.sam.user)
      assert [words] = texts(open(ctx.conn, runs(ctx.scope)), row)
      assert words =~ "With Former member"
    end

    # What the open list `list` says of the run of the queue `queued`. The window of the
    # change before may be open: its end applies this one.
    defp row_now(list, queued) do
      _ = :sys.get_state(list.pid)
      send(list.pid, :flush_runs)
      assert [words] = texts(list, "#run-#{record(queued).public_id}")
      words
    end

    defp hand_back!(ctx, work_item) do
      body = %{"version" => 1, "time" => body_time()}
      path = "/v1/work-items/#{work_item.public_id}/hand-back"
      assert member_post(ctx, path, body).status == 204
    end

    test "an open list says who took a waiting run, also once it is handed back", ctx do
      %{work_item: work_item, runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])
      list = open(ctx.conn, runs(ctx.scope))
      assert row_now(list, queued) =~ "The workspace's process"

      assert %{"run" => %{"run_id" => _id}} = ctx |> take(work_item) |> signed!(200)
      words = row_now(list, queued)
      assert words =~ "Running"
      assert words =~ "With #{ctx.name}"
      refute words =~ "The workspace's process"

      hand_back!(ctx, work_item)
      words = row_now(list, queued)
      refute words =~ "Running"
      assert words =~ "With #{ctx.name}"
    end

    test "an open list says whom a waiting run waits for, until a hand back or a free", ctx do
      # Its harness is not read yet, so a take gives sam the work item and no run.
      work_item = Apiary.StagesFixtures.taken_in_fixture(ctx.scope)
      queued = Apiary.StagesFixtures.newest_run(work_item)
      list = open(ctx.conn, runs(ctx.scope))
      refute row_now(list, queued) =~ ctx.name

      for leave <- [
            fn -> hand_back!(ctx, work_item) end,
            fn -> assert :ok = MemberRun.free(ctx.scope, stored(work_item)) end
          ] do
        assert %{"waits_for" => "harness"} = ctx |> take(work_item) |> signed!(200)
        words = row_now(list, queued)
        assert words =~ "Queued"
        assert words =~ "With #{ctx.name}"

        leave.()
        words = row_now(list, queued)
        assert words =~ "Queued"
        refute words =~ ctx.name
      end
    end

    test "a machine's run keeps the workspace's process, its tabs, its menu and Details", ctx do
      %{runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])
      pool = Apiary.NodesFixtures.pool_fixture(ctx.scope)
      key = Apiary.AccessKeysFixtures.enrolled_key_fixture(ctx.scope, pool).access_key
      %{run: run} = Apiary.DispatchedRunsFixtures.handed_over(ctx.scope, key, queued, %{})

      assert [words] = texts(open(ctx.conn, runs(ctx.scope)), "#run-#{run.public_id}")
      assert words =~ "The workspace's process"

      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      refute has_element?(view, "#run-with")
      refute has_element?(view, "#rail-with")
      refute has_element?(view, "#member-steps")
      assert has_element?(view, "#run-menu")
      assert has_element?(view, "#run-tab-terminal")
      assert has_element?(view, "#run-tab-connections")
      assert has_element?(view, "#rail-host")
    end
  end

  describe "a run of a work item that another person freed" do
    defp freed!(ctx, scope) do
      %{run: run, work_item: work_item} = member_run_fixture(ctx.sam)
      :ok = MemberRun.free(scope, work_item)
      run
    end

    test "reads who freed it, on its page and in its preview", ctx do
      run = freed!(ctx, ctx.scope)
      freed = "freed by #{User.short_name(ctx.scope.user.email)}"
      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))

      assert texts(view, "#run-state") == ["Cancelled"]
      assert texts(view, "#run-reason") == [freed]
      assert texts(view, "#rail-reason") == [freed]
      refute has_element?(view, "#run-cancelled")

      # A change of the run, which the page follows, keeps it.
      Apiary.Runs.broadcast_changed(Repo.get!(Run, run.id))
      assert texts(view, "#run-reason") == [freed]

      list = open(ctx.conn, runs(ctx.scope, "?run=#{run.number}"))
      render_hook(list, "viewport", %{"wide" => true})
      render_async(list)
      assert [head] = texts(list, "#runs-preview .q-pv-h")
      assert head =~ "Cancelled" and head =~ freed
    end

    test "reads Former member once that person's account is deleted", ctx do
      %{scope: lea} = member_fixture(ctx.scope)
      run = freed!(ctx, lea)
      {:ok, _deleted} = Apiary.Accounts.delete_user(lea)
      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert texts(view, "#run-state") == ["Cancelled"]
      assert texts(view, "#run-reason") == ["freed by Former member"]
    end

    test "reads Cancelled alone where the member's account was deleted instead", ctx do
      %{run: run} = member_run_fixture(ctx.sam)
      {:ok, _deleted} = Apiary.Accounts.delete_user(ctx.sam)
      view = open(ctx.conn, runs(ctx.scope, "/#{run.number}"))
      assert texts(view, "#run-state") == ["Cancelled"]
      refute has_element?(view, "#run-reason")
    end
  end

  test "the preview from 1920 px has the facts of the run's page", ctx do
    %{run: run} = taken!(ctx)
    view = open(ctx.conn, runs(ctx.scope, "?run=#{run.number}"))
    render_hook(view, "viewport", %{"wide" => true})
    render_async(view)

    assert texts(view, "#runs-preview .q-pv-m > span") == ["With #{ctx.name}", "claude"]
    assert texts(view, "#runs-preview dt") == ["Started", "Duration", "Process", "Run id"]
    refute has_element?(view, "#runs-preview .q-pv-term")
  end
end

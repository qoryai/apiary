defmodule ApiaryWeb.MemberLeaveTest do
  # Free work item and Hand back (`ApiaryWeb.MemberComponents`), on the work item page and on
  # the run page of a member's live run: who sees which button, what the dialog says for each
  # state of the work item, what its confirm does, and an open dialog whose state changes. Not
  # async: the stubs of the run API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.MemberRunsFixtures
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2, installed_key_fixture: 1]
  import Apiary.DispatchedRunsFixtures, only: [handed_over: 4, workspace_gateway!: 1]

  import Apiary.NodesFixtures,
    only: [
      instance_gateway_fixture: 0,
      instance_pool_fixture: 1,
      pool_fixture: 1,
      pool_fixture: 2
    ]

  import Apiary.OrganisationsFixtures

  import Apiary.StagesFixtures,
    only: [end_run_of_queue!: 3, explore_gate_fixture: 1, newest_run: 1]

  import ApiaryWeb.MemberCalls

  alias Apiary.Accounts.User
  alias Apiary.Dispatches.{DispatchRun, MemberRun}
  alias Apiary.{Repo, Stages}
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @passed %{"verdict" => "passed"}

  setup {Apiary.DataCase, :without_registry}
  setup :register_and_log_in_user

  # The reader owns the workspace, which the instance's pool serves, ready but for a test
  # tagged `pool: :no_key`; `sam` is another member.
  setup %{scope: scope} = tags do
    :ok = ApiaryWeb.RunApiStubs.install()
    pool = instance_pool_fixture(name: "installed", installed_as: "pool")
    installed_key_fixture(instance_gateway_fixture())
    if tags[:pool] != :no_key, do: installed_key_fixture(pool)
    %{scope: sam} = member_fixture(scope)
    %{sam: sam, name: User.short_name(sam.user.email), key: login(sam)}
  end

  # sam has a work item in Build, and its run.
  defp taken!(ctx) do
    %{work_item: work_item, runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])
    assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)
    work_item = stored(work_item)
    run = Repo.get_by!(Run, node_run_id: run_id)
    Map.merge(ctx, %{work_item: work_item, queued: queued, run_id: run_id, run: run})
  end

  # A pool of the workspace, ready, in place of the instance's. Returns its key.
  defp ready_pool!(scope, name) do
    workspace_gateway!(scope)
    enrolled_key_fixture(scope, pool_fixture(scope, %{name: name})).access_key
  end

  defp item_page(%{scope: scope, work_item: work_item}),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"

  defp run_page(%{scope: scope, run: run}),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}"

  defp open(ctx, path, user \\ nil) do
    conn = if user, do: log_in_user(build_conn(), user), else: ctx.conn
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # The dialog that `button` opens: its question, its text, nil for none, and its buttons.
  defp dialog(view, button) do
    view |> element(button) |> render_click()
    dialog(view)
  end

  defp dialog(view) do
    line = if has_element?(view, "#leave-dialog-line"), do: text(view, "#leave-dialog-line")

    {text(view, "#leave-dialog-title"), line,
     {text(view, "#leave-dialog-cancel"), text(view, "#leave-dialog-go")}}
  end

  defp confirm(view), do: view |> element("#leave-dialog-form") |> render_submit()

  defp has?(%{work_item: %{id: id}}), do: WorkItem.with_member?(Repo.get!(WorkItem, id))

  describe "a member's live run" do
    test "another member frees the work item from its page", ctx do
      ctx = taken!(ctx)
      view = open(ctx, item_page(ctx))
      since = ApiaryWeb.Format.time(ctx.work_item.member_since)

      assert text(view, "#work-item-with") == "With #{ctx.name} since #{since} Free work item"
      refute render(view) =~ "Cancel Build"

      assert dialog(view, "#work-item-leave") ==
               {"Free work item ##{ctx.work_item.number}?",
                "#{ctx.name}'s run is cancelled. Build starts on the Qory Pool.",
                {"Cancel", "Free work item"}}

      view |> element("#leave-dialog-cancel") |> render_click()
      refute has_element?(view, "#leave-dialog")
      assert has?(ctx)

      view |> element("#work-item-leave") |> render_click()
      confirm(view)
      refute has_element?(view, "#leave-dialog")
      refute has_element?(view, "#work-item-with")
      refute has?(ctx)
      assert %{state: "cancelled"} = stored(ctx.run)
    end

    test "the member hands it back from its page", ctx do
      ctx = taken!(ctx)
      view = open(ctx, item_page(ctx), ctx.sam.user)
      since = ApiaryWeb.Format.time(ctx.work_item.member_since)
      assert text(view, "#work-item-with") == "With you since #{since} Hand back"

      assert dialog(view, "#work-item-leave") ==
               {"Hand back work item ##{ctx.work_item.number}?",
                "Your run is cancelled. Build starts on the Qory Pool.", {"Cancel", "Hand back"}}

      confirm(view)
      refute has?(ctx)
      assert %{state: "cancelled", reason: "released"} = stored(ctx.run)
    end

    test "the run page has the same button and dialog, in place of Cancel run", ctx do
      ctx = taken!(ctx)
      number = ctx.work_item.number
      view = open(ctx, run_page(ctx))
      refute has_element?(view, "#run-cancel")

      assert dialog(view, "#run-leave") ==
               {"Free work item ##{number}?",
                "#{ctx.name}'s run is cancelled. Build starts on the Qory Pool.",
                {"Cancel", "Free work item"}}

      sam = open(ctx, run_page(ctx), ctx.sam.user)

      assert {"Hand back work item #" <> _number, "Your run is cancelled." <> _pool, _buttons} =
               dialog(sam, "#run-leave")

      confirm(sam)
      refute has_element?(sam, "#run-leave")
      assert has_element?(sam, "#run-reason", "handed back")
      refute has?(ctx)

      # The other page's dialog closed with the run.
      refute has_element?(view, "#leave-dialog")
      refute has_element?(view, "#run-leave")
    end

    test "no page cancels it, whatever its browser sends", ctx do
      ctx = taken!(ctx)
      view = open(ctx, run_page(ctx))
      for event <- ["ask_cancel_run", "cancel_run"], do: render_click(view, event)
      refute has_element?(view, "#run-cancel-confirm")

      view = open(ctx, item_page(ctx))
      run = %{"run" => ctx.run.public_id}
      for event <- ["ask_cancel_run", "cancel_run"], do: render_click(view, event, run)
      assert %{state: "running", cancel_requested_at: nil} = stored(ctx.run)
      assert has?(ctx)
      assert has_element?(view, "#work-item-leave")
    end

    test "a cancel of a machine's run that comes after the member's take over is no second one",
         ctx do
      %{work_item: work_item, runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])
      key = ready_pool!(ctx.scope, "hall-7")
      %{run: run} = handed_over(ctx.scope, key, queued, %{})
      run = stored(run)
      ctx = Map.merge(ctx, %{work_item: work_item, run: run})
      run_view = open(ctx, run_page(ctx))
      item_view = open(ctx, item_page(ctx))
      assert has_element?(run_view, "#run-cancel")
      assert render(item_view) =~ "Cancel Build"

      assert %{"waits_for" => "run"} =
               ctx |> take(work_item, %{"cancel_run" => queued.run_id}) |> signed!(200)

      cancelled = stored(run)
      assert cancelled.cancel_requested_by_id == ctx.sam.user.id

      render_click(run_view, "cancel_run")
      render_click(item_view, "cancel_run", %{"run" => run.public_id})
      assert stored(run) == cancelled
      assert has?(ctx)

      for view <- [run_view, item_view] do
        assert render(view) =~ "Cancelling"
        refute render(view) =~ "Cancel Build"
        refute has_element?(view, "#run-cancel")
      end
    end

    test "the dialog names the workspace's one pool, and none where there are more", ctx do
      ctx = taken!(ctx)
      ready_pool!(ctx.scope, "hall-7")
      view = open(ctx, item_page(ctx))

      assert {_question, line, _buttons} = dialog(view, "#work-item-leave")
      assert line == "#{ctx.name}'s run is cancelled. Build starts on hall-7."

      view |> element("#leave-dialog-cancel") |> render_click()
      pool_fixture(ctx.scope)
      assert {_question, line, _buttons} = dialog(view, "#work-item-leave")
      assert line == "#{ctx.name}'s run is cancelled."
    end

    test "a run that lacks only its end keeps its results, so the dialog only asks", ctx do
      ctx = taken!(ctx)
      assert %{"session" => 2} = session_ends!(ctx, ctx.run_id, 1, @passed)

      item = open(ctx, item_page(ctx))
      run = open(ctx, run_page(ctx))

      for {view, button} <- [{item, "#work-item-leave"}, {run, "#run-leave"}] do
        assert {_question, "" <> _line, _buttons} = dialog(view, button)
      end

      # The dialogs are open as the last session ends.
      assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 2, @passed)

      for view <- [item, run] do
        send(view.pid, :quiet_tick)
        assert {"Free work item #" <> _number, nil, _buttons} = dialog(view)
      end

      confirm(item)
      refute has?(ctx)
      assert %{state: "completed"} = stored(ctx.run)
      assert %{stage_state: :at_gate} = Stages.at_row(stored(ctx.work_item))
    end

    test "a confirm of a dialog that says what is true no more shows what is", ctx do
      ctx = taken!(ctx)
      view = open(ctx, item_page(ctx))
      dialog(view, "#work-item-leave")
      # A pool of the workspace takes the place of the instance's, which tells no page.
      ready_pool!(ctx.scope, "hall-7")

      confirm(view)
      assert {_question, line, _buttons} = dialog(view)
      assert line == "#{ctx.name}'s run is cancelled. Build starts on hall-7."
      assert has?(ctx)

      confirm(view)
      refute has?(ctx)
    end

    test "an open dialog closes once its member has the work item no more", ctx do
      ctx = taken!(ctx)
      view = open(ctx, item_page(ctx))
      dialog(view, "#work-item-leave")

      assert :ok = MemberRun.hand_back(ctx.sam, ctx.work_item)
      refute has_element?(view, "#leave-dialog")
      refute has_element?(view, "#work-item-with")
    end
  end

  # kim has the work item in place of sam, which tells no page: its columns alone change.
  defp taken_over!(ctx, scope) do
    Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
      set: [member_id: scope.user.id, member_since: DateTime.utc_now()]
    )
  end

  describe "a work item that another member has by now" do
    setup ctx do
      %{scope: kim} = member_fixture(ctx.scope)
      work_item = with_member!(explore_gate_fixture(ctx.scope), ctx.sam.user)
      Map.merge(ctx, %{work_item: work_item, kim: kim})
    end

    test "a confirm frees nobody, closes the dialog and shows who has it", ctx do
      view = open(ctx, item_page(ctx))
      dialog(view, "#work-item-leave")
      taken_over!(ctx, ctx.kim)

      confirm(view)
      refute has_element?(view, "#leave-dialog")
      refute has_element?(view, "#flash-error")
      name = User.short_name(ctx.kim.user.email)
      assert has_element?(view, "#work-item-with", "With #{name} since")
      assert %{member_id: member_id} = stored(ctx.work_item)
      assert member_id == ctx.kim.user.id
    end

    test "the button opens no dialog for a member that the page does not show", ctx do
      view = open(ctx, item_page(ctx))
      taken_over!(ctx, ctx.kim)

      view |> element("#work-item-leave") |> render_click()
      refute has_element?(view, "#leave-dialog")
      name = User.short_name(ctx.kim.user.email)
      assert has_element?(view, "#work-item-with", "With #{name} since")

      assert {"Free work item #" <> _number, nil, _buttons} = dialog(view, "#work-item-leave")
    end

    test "the answer that another member has it closes the dialog, with no error", ctx do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}, current_scope: ctx.scope, leaving: %{}}
      }

      seen = ctx.work_item
      taken_over!(ctx, ctx.kim)
      assert {:error, {:work_item_taken, _held}} = answer = MemberRun.free(ctx.scope, seen)
      taken = ApiaryWeb.MemberComponents.left(socket, answer)
      assert %{leaving: nil, flash: flash} = taken.assigns
      assert flash == %{}

      gone = ApiaryWeb.MemberComponents.left(socket, {:error, :not_found})
      assert %{leaving: nil, flash: %{"error" => "Reload the page." <> _rest}} = gone.assigns
    end
  end

  describe "a member's work item with no live run" do
    test "at a gate, others still approve, and the dialog only asks", ctx do
      work_item = explore_gate_fixture(ctx.scope)
      ctx = Map.put(ctx, :work_item, with_member!(work_item, ctx.sam.user))

      view = open(ctx, item_page(ctx))
      assert has_element?(view, "#work-item-with", "With #{ctx.name} since")
      assert has_element?(view, "[phx-click], [type=submit]", "Approve")

      assert dialog(view, "#work-item-leave") ==
               {"Free work item ##{work_item.number}?", nil, {"Cancel", "Free work item"}}

      sam = open(ctx, item_page(ctx), ctx.sam.user)
      assert {"Hand back work item #" <> _number, nil, _buttons} = dialog(sam, "#work-item-leave")

      confirm(view)
      refute has?(ctx)
      assert %{stage_state: :at_gate} = Stages.at_row(stored(work_item))
    end

    @tag pool: :no_key
    test "with no pool that is ready, the dialog names no start", ctx do
      %{work_item: waits} = in_targets!(ctx.scope, ["acme/shop"])
      waits = with_member!(waits, ctx.sam.user)
      view = open(ctx, item_page(Map.put(ctx, :work_item, waits)))
      assert {_question, nil, _buttons} = dialog(view, "#work-item-leave")

      ctx = taken!(ctx)
      view = open(ctx, item_page(ctx))
      assert {_question, line, _buttons} = dialog(view, "#work-item-leave")
      assert line == "#{ctx.name}'s run is cancelled."
    end

    test "taken from a machine whose run ended, the dialog says that the stage starts", ctx do
      work_item = waiting!(ctx.scope)
      queued = newest_run(work_item)
      handed_over(ctx.scope, ready_pool!(ctx.scope, "hall-7"), queued, %{})

      assert %{"waits_for" => "run"} =
               ctx |> take(work_item, %{"cancel_run" => queued.run_id}) |> signed!(200)

      # The machine's run has not ended, so nothing starts yet for sure.
      ctx = Map.put(ctx, :work_item, work_item)
      view = open(ctx, item_page(ctx))
      assert {_question, nil, _buttons} = dialog(view, "#work-item-leave")

      ended = %{state: "cancelled", exit_state: "cancelled"}
      end_run_of_queue!(stored(queued), nil, ended)
      view = open(ctx, item_page(ctx))

      assert {_question, "Explore starts on hall-7.", _buttons} =
               dialog(view, "#work-item-leave")

      confirm(view)
      refute has?(ctx)
      assert %DispatchRun{state: :waiting, attempt: 2} = newest_run(work_item)
    end

    test "at a gate, Approve does not say that a machine starts the next stage", ctx do
      save_build!(ctx.scope)
      work_item = explore_gate_fixture(ctx.scope)
      ctx = Map.put(ctx, :work_item, work_item)
      view = open(ctx, item_page(ctx))
      view |> element("#work-item-step-go") |> render_click()
      assert has_element?(view, "#spend-dialog-line", "Starts Build on the Qory Pool.")

      with_member!(work_item, ctx.sam.user)
      sam = open(ctx, item_page(ctx), ctx.sam.user)

      for view <- [open(ctx, item_page(ctx)), sam] do
        view |> element("#work-item-step-go") |> render_click()
        assert has_element?(view, "#spend-dialog")
        refute has_element?(view, "#spend-dialog-line")
      end

      # The member approves on the page as others do, and the run then waits for them.
      sam |> element("#spend-dialog-form") |> render_submit()
      assert %DispatchRun{state: :waiting} = queued = newest_run(work_item)
      assert {:member, _name} = Apiary.Runs.Waiting.reason(queued)
    end

    test "at a gate, Send does not say that a machine starts the stage again", ctx do
      work_item = explore_gate_fixture(ctx.scope)
      ctx = Map.put(ctx, :work_item, work_item)
      view = open(ctx, item_page(ctx))
      send_feedback(view, %{"comment" => "Round it up."})
      assert has_element?(view, "#spend-dialog-line", "on the Qory Pool.")

      with_member!(work_item, ctx.sam.user)
      view = open(ctx, item_page(ctx))
      send_feedback(view, %{"comment" => "Round it up."})
      assert has_element?(view, "#spend-dialog")
      refute has_element?(view, "#spend-dialog-line")
    end

    test "whose run waits, no line says that it waits for a machine", ctx do
      %{work_item: build} = in_targets!(ctx.scope, ["acme/shop"])
      explore = waiting!(ctx.scope)
      reads = "The agent reads the ticket"

      for {work_item, stage} <- [{build, "Build"}, {explore, "Explore"}] do
        ctx = Map.put(ctx, :work_item, work_item)
        assert render(open(ctx, item_page(ctx))) =~ "#{stage} starts when a machine is free."

        with_member!(work_item, ctx.sam.user)
        html = render(open(ctx, item_page(ctx)))
        assert html =~ "#{stage} is queued."
        assert html =~ reads
        refute html =~ "when a machine is free"
        refute html =~ "waits for a machine"
      end
    end

    test "while its next run waits, the dialog says that the stage starts", ctx do
      %{work_item: work_item, runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])
      # Another day, so the line has its date.
      since = ~U[2025-09-16 14:03:00.000000Z]
      ctx = Map.put(ctx, :work_item, with_member!(work_item, ctx.sam.user, since))
      view = open(ctx, item_page(ctx))

      assert text(view, "#work-item-with") ==
               "With #{ctx.name} since #{ApiaryWeb.Format.day_time(since)} Free work item"

      assert {_question, "Build starts on the Qory Pool.", _buttons} =
               dialog(view, "#work-item-leave")

      confirm(view)
      refute has?(ctx)
      assert %DispatchRun{state: :waiting} = stored(queued)
    end
  end

  test "a work item that no member has shows none of it", ctx do
    %{work_item: work_item} = in_targets!(ctx.scope, ["acme/shop"])
    view = open(ctx, item_page(Map.put(ctx, :work_item, work_item)))
    refute has_element?(view, "#work-item-with")
    refute has_element?(view, "#work-item-leave")
    render_click(view, "ask_leave")
    refute has_element?(view, "#leave-dialog")
  end

  test "a machine's run keeps Cancel run and has no Free work item", ctx do
    %{runs: [queued]} = in_targets!(ctx.scope, ["acme/shop"])

    Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id), set: [state: :handed_over])

    run =
      record(queued)
      |> Ecto.Changeset.change(state: "running", started_at: DateTime.utc_now())
      |> Repo.update!()

    view = open(ctx, run_page(Map.put(ctx, :run, run)))
    assert has_element?(view, "#run-cancel", "Cancel run")
    refute has_element?(view, "#run-leave")
  end
end

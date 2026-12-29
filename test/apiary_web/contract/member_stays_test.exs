defmodule ApiaryWeb.Contract.MemberStaysTest do
  # What comes for a work item while a member has it in a program on their computer, with
  # their run live and with none: an event of its change request, what others do in the
  # browser, and a return by a later stage each queue a run as on a machine, which no
  # machine claims and the member's next take gives. Not async: the stubs of the run API
  # are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.DispatchedRunsFixtures, only: [walked_claim: 2, workspace_gateway!: 1]
  import Apiary.NodesFixtures, only: [pool_fixture: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures, only: [end_run!: 2, explore_gate_fixture: 1, start_id: 1]
  import Apiary.WorkItemsFixtures, only: [questions_result: 1]
  import ApiaryWeb.MemberCalls

  alias Apiary.{Dispatches, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.{DispatchRun, MemberRun}
  alias Apiary.Facts.Fact
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @passed %{"verdict" => "passed"}
  @requested %{
    "verdict" => "changes-requested",
    "points" => [%{"text" => "The checkout still reads the old price.", "action" => "run_again"}]
  }
  @comment %{
    author_name: "Riley Example",
    text: "Round the tax too.",
    url: "https://forge.example.com/acme/shop/pull/34#comment-1"
  }

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    _gateway = workspace_gateway!(owner)
    pool_key = enrolled_key_fixture(owner, pool_fixture(owner)).access_key
    %{owner: owner, scope: scope, key: login(scope), pool_key: pool_key}
  end

  # The member has a work item at the gate of Build, with nothing running.
  defp at_gate!(ctx) do
    {work_item, change_request} = at_build_gate!(ctx.owner)
    ctx = Map.merge(ctx, %{work_item: work_item, change_request: change_request})
    nothing!(ctx)
    ctx
  end

  defp event!(ctx, kind, changes \\ %{}),
    do: change_event!(ctx.work_item, ctx.change_request, kind, changes)

  defp stage(ctx), do: Stages.at_row(stored(ctx.work_item))

  defp waiting(ctx) do
    Repo.all(
      from d in DispatchRun,
        where: d.work_item_id == ^ctx.work_item.id and d.state == :waiting,
        order_by: d.attempt
    )
  end

  defp nothing!(ctx) do
    body = ctx |> take(ctx.work_item) |> signed!(200)
    refute Map.has_key?(body, "run") or Map.has_key?(body, "waits_for")
  end

  # The one run that waits, with its harness read, that no machine claims.
  defp queued!(ctx, workflow) do
    assert [%DispatchRun{workflow: ^workflow} = queued] = waiting(ctx)
    read!(queued, workflow)
    assert walked_claim(ctx.pool_key, Dispatches.now()) == {:ok, :none}
    queued
  end

  defp gets!(ctx, %DispatchRun{run_id: run_id}) do
    assert %{"run" => %{"run_id" => ^run_id}} = ctx |> take(ctx.work_item) |> signed!(200)
    assert stored(ctx.work_item).member_id == ctx.scope.user.id
  end

  # The member's live run of the process `process`, started by the event `kind`.
  defp live!(ctx, kind, process) do
    event!(ctx, kind)
    queued = queued!(ctx, process)
    gets!(ctx, queued)
    queued
  end

  # The end of the member's run, as their program sends it.
  defp ended!(ctx, %DispatchRun{run_id: run_id}, session \\ 1, verdict \\ @passed) do
    next = session_ends!(ctx, run_id, session, verdict)
    assert run_post(ctx, run_id, "/end", %{"state" => "succeeded"}, session).status == 204
    next
  end

  defp request_changes(ctx) do
    Stages.request_changes(ctx.owner, stage(ctx), "Round the total up.", nil,
      expect_stage: build()
    )
  end

  # "Run again" on a comment from outside, which starts nothing by itself.
  defp run_again(ctx) do
    event!(ctx, "change.review_commented", %{comment: @comment})
    assert waiting(ctx) == []
    fact = Repo.one!(from f in Fact, where: f.kind == "change.review_commented")

    WorkItems.round_on_comment(ctx.owner, stage(ctx), fact.id, expect_stage: build())
  end

  defp come!(ctx, :conflict), do: event!(ctx, "change.conflicted")
  defp come!(ctx, :checks), do: event!(ctx, "change.checks_failed")

  for {name, what, process, live} <- [
        {"a conflict", :conflict, "resolve-conflicts", {"change.checks_failed", "fix-checks"}},
        {"failed checks", :checks, "fix-checks", {"change.conflicted", "resolve-conflicts"}}
      ] do
    test "#{name} with nothing running waits for the member", ctx do
      ctx = at_gate!(ctx)
      come!(ctx, unquote(what))
      gets!(ctx, queued!(ctx, unquote(process)))
    end

    test "#{name} with the member's run live waits for its end", ctx do
      ctx = at_gate!(ctx)
      {kind, workflow} = unquote(Macro.escape(live))
      live = live!(ctx, kind, workflow)
      come!(ctx, unquote(what))
      queued = queued!(ctx, unquote(process))
      gets!(ctx, live)
      ended!(ctx, live)
      gets!(ctx, queued)
    end
  end

  for {name, act} <- [{"Request changes", :request_changes}, {"a comment", :run_again}] do
    test "#{name} with nothing running waits for the member", ctx do
      ctx = at_gate!(ctx)
      assert {:ok, _work_item} = unquote(act)(ctx)
      gets!(ctx, queued!(ctx, "triage-review"))
    end

    # As with a machine's run that reads no note.
    test "#{name} is refused while the member's run is live, and comes after it", ctx do
      ctx = at_gate!(ctx)
      live = live!(ctx, "change.checks_failed", "fix-checks")
      assert {:error, {:run_active, _number}} = unquote(act)(ctx)
      assert waiting(ctx) == []
      ended!(ctx, live)
      assert {:ok, _work_item} = unquote(act)(ctx)
      gets!(ctx, queued!(ctx, "triage-review"))
    end
  end

  describe "what another member does in the browser" do
    test "answers of the questions wait for the member", ctx do
      work_item = ctx.owner |> waiting!() |> end_run!(questions_result(["Which sale?"]))
      assert %{stage_state: :waiting_answers} = work_item
      ctx = Map.put(ctx, :work_item, work_item)
      nothing!(ctx)

      assert {:ok, _work_item} = WorkItems.answer(ctx.owner, work_item, 1, %{"1" => "This one."})
      gets!(ctx, queued!(ctx, "explore-a-ticket"))
    end

    test "Approve waits for the member", ctx do
      :ok = save_build!(ctx.owner)
      ctx = Map.put(ctx, :work_item, explore_gate_fixture(ctx.owner))
      nothing!(ctx)
      assert {:ok, _work_item} = approve(ctx, explore())
      gets!(ctx, queued!(ctx, "plan-the-build"))
    end

    # As with a machine's run beside the gate.
    test "Approve is refused while the member's run is live", ctx do
      ctx = at_gate!(ctx)
      _live = live!(ctx, "change.checks_failed", "fix-checks")
      assert {:error, {:run_active, _number}} = approve(ctx, build())
    end

    test "Move back with nothing running waits for the member", ctx do
      ctx = at_gate!(ctx)
      move_back!(ctx)
      gets!(ctx, queued!(ctx, "explore-a-ticket"))
    end

    test "Move back with the member's run live gives it no more sessions", ctx do
      %{work_item: work_item, runs: [live]} = in_targets!(ctx.owner, ["acme/shop"])
      ctx = Map.put(ctx, :work_item, work_item)
      gets!(ctx, live)
      move_back!(ctx)
      queued = queued!(ctx, "explore-a-ticket")
      gets!(ctx, live)

      report = %{"session" => 1, "state" => "succeeded", "reason" => nil}
      conn = run_post(ctx, live.run_id, "/next-session", report)
      assert %{"error" => "run_ended"} = signed!(conn, 409)
      assert run_post(ctx, live.run_id, "/end", %{"state" => "succeeded"}).status == 204
      gets!(ctx, queued)
    end

    defp approve(ctx, stage_id),
      do: Stages.approve(ctx.owner, stage(ctx), nil, expect_stage: stage_id)

    defp move_back!(ctx) do
      assert {:ok, _work_item} =
               Stages.move(ctx.owner, stage(ctx), explore(), nil, expect_stage: build())
    end
  end

  test "a decision of the member starts a run that waits for them, and none once freed", ctx do
    :ok = save_build!(ctx.owner)
    ctx = Map.put(ctx, :work_item, explore_gate_fixture(ctx.owner))
    decision = decision(ctx)

    assert :ok = MemberRun.free(ctx.owner, stored(ctx.work_item))
    assert %{"error" => "not_taken"} = ctx |> sends(decision) |> signed!(409)
    assert waiting(ctx) == []

    # Taken again, nothing changed: the same decision goes through.
    assert decision(ctx) == decision
    assert sends(ctx, decision).status == 204
    assert stored(ctx.work_item).member_id == ctx.scope.user.id
    gets!(ctx, queued!(ctx, "explore-a-ticket"))
  end

  defp decision(ctx),
    do: ctx |> take(ctx.work_item) |> signed!(200) |> Map.fetch!("decision")

  defp sends(ctx, %{"seen" => seen, "acts" => acts}) do
    %{"id" => act} = Enum.find(acts, &(&1["label"] == "Send"))
    body = %{"version" => 1, "time" => body_time(), "runtime" => "claude"}
    sent = %{"seen" => seen, "act" => act, "comment" => "Shorter."}
    path = "/v1/work-items/#{ctx.work_item.public_id}/decide"
    member_post(ctx, path, Map.merge(body, sent))
  end

  test "a return by a later stage waits for the member", ctx do
    verify = %{"workflow" => "verify-a-ticket", "return" => %{"stage" => build(), "limit" => 2}}

    %{work_item: work_item, runs: [run]} =
      in_targets!(ctx.owner, ["acme/shop"], %{"gate" => %{"kind" => "none"}}, [
        %{"id" => "st_m1mqbeywdg", "name" => "Verify", "sequence" => [verify]}
      ])

    ctx = Map.put(ctx, :work_item, work_item)
    gets!(ctx, run)
    session_ends!(ctx, run.run_id, 1, @passed)
    ended!(ctx, run, 2)

    verify = queued!(ctx, "verify-a-ticket")
    gets!(ctx, verify)
    ended!(ctx, verify, 1, @requested)
    gets!(ctx, queued!(ctx, "plan-the-build"))
  end

  test "a conflict goes before a run that waited first", ctx do
    ctx = at_gate!(ctx)
    event!(ctx, "change.checks_failed")
    event!(ctx, "change.conflicted")
    [checks, conflict] = waiting(ctx)
    read!(checks, "fix-checks")
    read!(conflict, "resolve-conflicts")
    assert conflict.list_entry_id == start_id("resolve-conflicts")
    gets!(ctx, conflict)
    ended!(ctx, conflict)
    gets!(ctx, checks)
  end
end

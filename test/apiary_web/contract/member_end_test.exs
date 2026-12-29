defmodule ApiaryWeb.Contract.MemberEndTest do
  # `POST /v1/runs/<run_id>/end`: the end of a run that a member has, as their program says
  # it (`Apiary.Dispatches.RunEnd.member_ended/3`), after the calls of the run API that lead
  # to it, each signed with the key of a log-in from the terminal. Not async: the stubs of
  # the run API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures, only: [sealed_run_fixture: 1]
  import ApiaryWeb.MemberCalls

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.{Repo, Stages}
  alias Apiary.Runs.Run
  alias Apiary.Stages.{Escalation, Session}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @passed %{"verdict" => "passed"}
  @succeeded %{"state" => "succeeded"}

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{owner: owner, scope: scope, key: login(scope)}
  end

  # The member's run of a work item in Build, taken through the endpoint.
  defp in_build!(ctx, build \\ %{}) do
    %{work_item: work_item, runs: [queued]} = in_targets!(ctx.owner, ["acme/shop"], build)
    %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)
    assert run_id == queued.run_id
    Map.merge(ctx, %{work_item: work_item, queued: queued, run_id: run_id})
  end

  defp end_run(ctx, body, session \\ 1), do: run_post(ctx, ctx.run_id, "/end", body, session)

  defp ended!(conn) do
    assert conn.status == 204, conn.resp_body
    assert conn.resp_body == ""
    assert signed_answer?(conn)
  end

  defp stage(work_item), do: Stages.at_row(stored(work_item))

  test "a run that passed takes its stage to the gate, and the same end again is 204", ctx do
    ctx = in_build!(ctx)

    assert %{"next" => "session", "session" => 2} = session_ends!(ctx, ctx.run_id, 1, @passed)
    assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 2, @passed)

    ctx |> end_run(@succeeded, 2) |> ended!()
    assert %{state: :ended, end_cause: :run_ended} = stored(ctx.queued)

    assert %Run{state: "completed", exit_state: "completed", reason: nil, lost_at: nil} =
             run = record(ctx.queued)

    assert run.duration_ms == DateTime.diff(run.exited_at, run.started_at, :millisecond)
    assert %{stage_state: :at_gate} = stage(ctx.work_item)

    # The person has the work item until they hand it back.
    assert stored(ctx.work_item).member_id == ctx.scope.user.id

    ctx |> end_run(@succeeded, 2) |> ended!()
    ctx |> end_run(%{}, 2) |> ended!()
    assert record(ctx.queued) == run

    for other <- [%{"state" => "failed"}, Map.put(@succeeded, "exit_code", 0)] do
      assert ctx |> end_run(other, 2) |> signed!(409) == %{"error" => "run_ended"}
    end

    # Every other POST of the run is refused too.
    conn = run_post(ctx, ctx.run_id, "/verdict", @passed, 2)
    assert %{"error" => "run_ended"} = signed!(conn, 409)
  end

  test "a run that failed, or that its member stopped, escalates its stage", ctx do
    for {body, state, reason} <- [
          {%{"state" => "failed", "reason" => "run_api_failed", "exit_code" => 1}, "failed",
           "run_api_failed"},
          {%{"state" => "cancelled", "reason" => "interrupted"}, "cancelled", nil}
        ] do
      ctx = in_build!(ctx)
      ctx |> end_run(body) |> ended!()

      assert %Run{state: ^state, exit_reason: ^reason, released_at: nil} = record(ctx.queued)
      assert %{stage_state: :escalated} = stage(ctx.work_item)
      ctx |> end_run(body) |> ended!()

      # With no answer that was the end, the empty body is none.
      assert ctx |> end_run(%{}) |> signed!(400) == %{
               "error" => "invalid_request",
               "names" => ["body"]
             }
    end
  end

  describe "the empty body" do
    test "is the state and reason of the last next-session request", ctx do
      ctx = in_build!(ctx)
      report = %{"state" => "failed", "reason" => "agent_failed"}
      assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 1, nil, report)

      ctx |> end_run(%{}) |> ended!()

      assert %Run{state: "failed", exit_reason: "agent_failed", exit_code: nil} =
               record(ctx.queued)

      ctx |> end_run(%{}) |> ended!()
      ctx |> end_run(report) |> ended!()
      assert ctx |> end_run(@succeeded) |> signed!(409) == %{"error" => "run_ended"}
    end

    test "is refused before the answer end, and changes nothing", ctx do
      ctx = in_build!(ctx)
      assert ctx |> end_run(%{}, 0) |> signed!(400)
      assert %{"next" => "session"} = session_ends!(ctx, ctx.run_id, 1, @passed)
      assert ctx |> end_run(%{}) |> signed!(400)
      assert stored(ctx.queued).state == :handed_over
      assert record(ctx.queued).state == "running"
    end

    test "is succeeded where the request before the first session got the end", ctx do
      ctx = in_build!(ctx)

      Repo.insert!(%Session{
        organisation_id: ctx.queued.organisation_id,
        workspace_id: ctx.queued.workspace_id,
        dispatch_run_id: ctx.queued.id,
        sequence: 0,
        forager_session: 0,
        workflow: "plan-the-build",
        round: 1,
        stage_entry: 0,
        response: %{"next" => "end"}
      })

      ctx |> end_run(%{}, 0) |> ended!()
      assert %Run{exit_state: "completed", exit_reason: nil} = record(ctx.queued)
    end

    test "is that of a session of a stage that shares no run, which steps at the end", ctx do
      ctx = in_build!(ctx, %{"shared_run" => false})
      report = %{"state" => "failed", "reason" => "agent_failed"}
      assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 1, @passed, report)

      # The row keeps the session's end for the run's, and no page reads the run as
      # stopped before its end.
      assert [%Session{state: "failed", reason: "agent_failed", response: nil}] =
               Repo.all(
                 from s in Session, where: s.dispatch_run_id == ^ctx.queued.id and s.sequence > 0
               )

      assert %{stage_state: :running} = stage(ctx.work_item)
      assert [%{verdict: before} | _rest] = Stages.runs(stored(ctx.work_item))
      assert before != nil

      ctx |> end_run(%{}) |> ended!()
      assert %Run{state: "failed", exit_reason: "agent_failed"} = record(ctx.queued)
      assert %{stage_state: :escalated} = stage(ctx.work_item)
    end
  end

  test "a stage that shares no run goes on to its next entry, whose run waits for the member",
       ctx do
    ctx = in_build!(ctx, %{"shared_run" => false})
    assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 1, @passed)
    ctx |> end_run(@succeeded) |> ended!()

    assert [%{state: :ended}, %{state: :waiting} = next] = stage_runs(ctx.work_item, build())
    read!(next, "implement-changes")

    assert %{"run" => %{"run_id" => run_id, "session" => 1}} =
             ctx |> take(ctx.work_item) |> signed!(200)

    assert run_id == next.run_id
  end

  test "a run that asks for variables escalates, and no run waits for them", ctx do
    ctx = in_build!(ctx)

    asks = %{
      "verdict" => "escalate",
      "points" => [
        %{
          "text" => "Add SITE_URL.",
          "action" => "run_again",
          "variables" => ["SITE_URL"]
        }
      ]
    }

    assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 1, asks)
    ctx |> end_run(@succeeded) |> ended!()

    assert %Run{state: "failed", exit_state: "completed"} = record(ctx.queued)
    assert [%DispatchRun{state: :ended}] = stage_runs(ctx.work_item, build())
    assert %{stage_state: :escalated} = stage(ctx.work_item)
    assert Repo.exists?(from e in Escalation, where: e.work_item_id == ^ctx.work_item.id)
  end

  test "a next session whose input cannot be formed ends the run, which fails", ctx do
    ctx = in_build!(ctx)

    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id), set: [item_id: nil])

    assert run_post(ctx, ctx.run_id, "/verdict", @passed).status in [200, 201]
    report = %{"session" => 1, "state" => "succeeded", "reason" => nil}
    conn = run_post(ctx, ctx.run_id, "/next-session", report)
    assert %{"error" => "run_ended"} = signed!(conn, 409)

    assert %{state: :ended, end_cause: :ticket_gone} = stored(ctx.queued)
    assert %Run{state: "failed", exited_at: %DateTime{}} = record(ctx.queued)
    assert ctx |> end_run(@succeeded) |> signed!(409) == %{"error" => "run_ended"}
  end

  test "a body outside the contract is 400, with its member", ctx do
    ctx = in_build!(ctx)

    for {body, name} <- [
          {"[]", "body"},
          {%{"reason" => "agent_failed"}, "state"},
          {%{"state" => "paused"}, "state"},
          {Map.put(@succeeded, "reason", "Not a code"), "reason"},
          {Map.put(@succeeded, "exit_code", -2), "exit_code"},
          {Map.put(@succeeded, "outputs", ["report"]), "outputs"},
          {Map.put(@succeeded, "fault", %{"module" => "core"}), "fault"},
          {Map.put(@succeeded, "must_understand", ["/later"]), "must_understand"}
        ] do
      assert ctx |> end_run(body) |> signed!(400) == %{
               "error" => "invalid_request",
               "names" => [name]
             }
    end

    outputs = %{"state" => "failed", "reason" => "outputs_invalid", "outputs" => ["report"]}
    ctx |> end_run(outputs) |> ended!()
    assert record(ctx.queued).exit_outputs == ["report"]
  end

  test "only the member who has the run ends it", ctx do
    ctx = in_build!(ctx)
    other = %{ctx | key: login(ctx.owner)}
    assert other |> end_run(@succeeded) |> signed!(404) == %{"error" => "not_found"}

    machine = sealed_run_fixture(ctx.owner)
    conn = run_post(ctx, machine.run.node_run_id, "/end", @succeeded)
    assert signed!(conn, 404) == %{"error" => "not_found"}

    # A gateway's key, and a request with no time.
    conn = end_run(%{ctx | key: machine.secrets_key}, @succeeded)
    assert json_response(conn, 401) == %{"error" => "unauthorized"}

    conn = member_post(ctx, "/v1/runs/#{ctx.run_id}/end?session=1", @succeeded)
    assert signed!(conn, 400) == %{"error" => "invalid_request", "names" => ["time"]}
    assert stored(ctx.queued).state == :handed_over
  end
end

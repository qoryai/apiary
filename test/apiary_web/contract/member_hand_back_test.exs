defmodule ApiaryWeb.Contract.MemberHandBackTest do
  # What takes a work item back from the member who has it: their hand back,
  # `POST /v1/work-items/<work_item_id>/hand-back`, signed with the key of a log-in from the
  # terminal, a free, the close of the work item and the deletion of
  # the account (`Apiary.Dispatches.MemberRun.leave!/3`). Not async: the stubs of the run
  # API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.ContractFixtures
  import Apiary.DispatchedRunsFixtures, only: [walked_claim: 2, workspace_gateway!: 1]
  import Apiary.MemberRunsFixtures
  import Apiary.NodesFixtures, only: [pool_fixture: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures, only: [end_run!: 2, newest_run: 1, start_id: 1, starts_fixture: 2]
  import Apiary.WorkItemsFixtures, only: [understood_result: 0]
  import ApiaryWeb.MemberCalls
  import Phoenix.LiveViewTest

  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.{DispatchRun, MemberRun, WritableChanges}
  alias Apiary.Facts.Comments
  alias Apiary.{Accounts, Audit, Dispatches, Organisations, Repo, Runs, Stages, WorkItems}
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.Moves
  alias ApiaryWeb.Activity.Describer.Core
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @passed %{"verdict" => "passed"}

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{owner: owner, scope: scope, key: login(scope)}
  end

  # The member's run of a work item in Build, in its second session.
  defp in_build!(ctx, build \\ %{}) do
    %{work_item: work_item, runs: [queued]} = in_targets!(ctx.owner, ["acme/shop"], build)
    %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)
    ctx = Map.merge(ctx, %{work_item: work_item, queued: queued, run_id: run_id})

    if build == %{} do
      assert %{"next" => "session", "session" => 2} = session_ends!(ctx, run_id, 1, @passed)
    end

    ctx
  end

  defp hand_back(ctx, work_item, body \\ nil) do
    id = if is_binary(work_item), do: work_item, else: work_item.public_id
    body = body || %{"version" => 1, "time" => body_time()}
    member_post(ctx, "/v1/work-items/#{id}/hand-back", body)
  end

  defp back!(conn) do
    assert conn.status == 204, conn.resp_body
    assert signed_answer?(conn)
  end

  defp stage(work_item), do: Stages.at_row(stored(work_item))

  # A stage whose sessions are a plan, then a loop of a change and its review; the member's
  # run is in the change of the second round, as the review asked for changes.
  @requested %{
    "verdict" => "changes-requested",
    "points" => [%{"text" => "The checkout still reads the old price.", "action" => "run_again"}]
  }

  defp in_round_two!(ctx) do
    loop = Enum.map(["implement-changes", "review-changes"], &%{"workflow" => &1})

    ctx =
      in_build!(ctx, %{
        "sequence" => [
          %{"workflow" => "plan-the-build"},
          %{"loop" => %{"rounds" => 3, "body" => loop}}
        ]
      })

    assert %{"workflow" => "implement-changes"} = session_ends!(ctx, ctx.run_id, 1, @passed)
    assert %{"workflow" => "review-changes"} = session_ends!(ctx, ctx.run_id, 2, nil)
    assert %{"workflow" => "implement-changes"} = session_ends!(ctx, ctx.run_id, 3, @requested)
    ctx
  end

  # The workflows with a verdict that counts.
  defp counted(ctx) do
    ctx.work_item |> stage() |> Stages.counted_verdict_versions() |> Enum.map(& &1.workflow)
  end

  # The verdicts that the next run of the stage reads, by workflow, and that run.
  defp next_run!(ctx) do
    [_left, next] = stage_runs(ctx.work_item, build())
    read!(next, next.workflow)
    assert %{"run" => %{"run_id" => run_id}} = ctx |> take(ctx.work_item) |> signed!(200)
    assert run_id == next.run_id
    read = ctx |> run_get(run_id, "/work-item") |> signed!(200)
    {next, Map.new(read["verdicts"], &{&1["workflow"], &1["verdict"]})}
  end

  # The run is over, and the place of its second session waits for a machine, which a claim
  # then takes. Its record has the reason `reason`.
  defp released!(ctx, reason) do
    assert %{member_id: nil, member_since: nil} = stored(ctx.work_item)
    assert %{state: :ended, end_cause: :released} = stored(ctx.queued)
    assert %Run{state: "cancelled", reason: ^reason} = run = record(ctx.queued)
    assert %{exit_state: nil, cancel_requested_at: nil} = run
    assert run.duration_ms >= 0

    assert [_released, %DispatchRun{state: :waiting} = next] =
             stage_runs(ctx.work_item, build())

    assert %{workflow: "implement-changes", stage_entry: 1, attempt: attempt} = next
    assert attempt == stored(ctx.queued).attempt + 1
    assert %{image_requeue: false, continues_id: nil} = next
    assert next.target_id == ctx.queued.target_id
    assert %{stage_state: :running} = stage(ctx.work_item)
    claimed!(ctx, next)
  end

  defp claimed!(ctx, %DispatchRun{id: id}) do
    _gateway = workspace_gateway!(ctx.owner)
    key = enrolled_key_fixture(ctx.owner, pool_fixture(ctx.owner)).access_key
    assert {:ok, %{run: %DispatchRun{id: ^id}}} = walked_claim(key, Dispatches.now())
  end

  describe "a hand back" do
    test "ends the run, and a machine takes its place in the stage", ctx do
      ctx = in_build!(ctx)
      ctx |> hand_back(ctx.work_item) |> back!()
      released!(ctx, "released")

      # Nobody has it: the same answer. The run's calls are refused.
      ctx |> hand_back(ctx.work_item) |> back!()
      assert length(stage_runs(ctx.work_item, build())) == 2
      conn = run_post(ctx, ctx.run_id, "/verdict", @passed, 2)
      assert %{"error" => "run_ended"} = signed!(conn, 409)
      conn = run_post(ctx, ctx.run_id, "/end", %{"state" => "succeeded"}, 2)
      assert %{"error" => "run_ended"} = signed!(conn, 409)
    end

    test "keeps what the sessions that ended gave for the run that goes on", ctx do
      ctx = in_round_two!(ctx)
      ctx |> hand_back(ctx.work_item) |> back!()

      assert {%{workflow: "implement-changes", stage_entry: 1, loop_entry: 0, round: 2},
              %{"plan-the-build" => "passed", "review-changes" => "changes-requested"}} =
               next_run!(ctx)
    end

    test "after a passed review goes on after it, and the review counts", ctx do
      names = ["plan-the-build", "review-changes", "write-the-docs"]
      ctx = in_build!(ctx, %{"sequence" => Enum.map(names, &%{"workflow" => &1})})
      session_ends!(ctx, ctx.run_id, 1, @passed)
      assert %{"workflow" => "write-the-docs"} = session_ends!(ctx, ctx.run_id, 2, @passed)
      ctx |> hand_back(ctx.work_item) |> back!()

      assert {%{workflow: "write-the-docs", stage_entry: 2},
              %{"plan-the-build" => "passed", "review-changes" => "passed"}} = next_run!(ctx)
    end

    test "of a run whose sessions ended is its end", ctx do
      ctx = in_build!(ctx)
      assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 2, @passed)
      ctx |> hand_back(ctx.work_item) |> back!()

      assert %{state: :ended, end_cause: :run_ended} = stored(ctx.queued)
      assert %Run{state: "completed", released_at: nil} = record(ctx.queued)
      assert [_one] = stage_runs(ctx.work_item, build())
      assert %{stage_state: :at_gate, member_id: nil} = stage(ctx.work_item)

      # The end that the program still sends is that one.
      assert run_post(ctx, ctx.run_id, "/end", %{}, 2).status == 204
    end

    test "of a run of a stage that shares none goes on at its entry", ctx do
      ctx = in_build!(ctx, %{"shared_run" => false})
      ctx |> hand_back(ctx.work_item) |> back!()
      assert %{end_cause: :released} = stored(ctx.queued)

      assert [_released, %{state: :waiting, workflow: "plan-the-build", stage_entry: 0}] =
               stage_runs(ctx.work_item, build())
    end

    test "of a work item with no live run lets a machine take what waits", ctx do
      work_item = waiting!(ctx.owner)
      with_member!(work_item, ctx.scope.user)
      ctx |> hand_back(work_item) |> back!()

      assert %{member_id: nil} = stored(work_item)
      assert [%{state: :waiting} = queued] = stage_runs(work_item, explore())
      claimed!(ctx, queued)
    end

    test "is refused for another member's, and not found out of reach", ctx do
      ctx = in_build!(ctx)
      other = %{ctx | key: login(ctx.owner)}

      assert %{"error" => "work_item_taken", "member" => _name, "since" => _since} =
               other |> hand_back(ctx.work_item) |> signed!(409)

      assert stored(ctx.queued).state == :handed_over

      %{scope: elsewhere} = sign_up_fixture()
      stranger = %{ctx | key: login(elsewhere)}

      for conn <- [hand_back(stranger, ctx.work_item), hand_back(ctx, "wi_none")],
          do: assert(signed!(conn, 404) == %{"error" => "not_found"})

      for body <- ["{}", %{"version" => 2, "time" => body_time()}],
          do: assert(ctx |> hand_back(ctx.work_item, body) |> signed!(400))

      old = %{"version" => 1, "time" => body_time(-301)}
      assert hand_back(ctx, ctx.work_item, old).status == 401
      assert stored(ctx.work_item).member_id == ctx.scope.user.id
    end
  end

  test "a free takes it back from any member, for a person who may start its stage", ctx do
    ctx = in_build!(ctx)
    %{scope: stranger} = sign_up_fixture()
    assert {:error, :not_found} = MemberRun.free(stranger, ctx.work_item)
    assert stored(ctx.work_item).member_id == ctx.scope.user.id

    seen = stored(ctx.work_item)
    assert :ok = MemberRun.free(ctx.owner, seen)
    released!(ctx, nil)
    assert record(ctx.queued).cancel_requested_by_id == ctx.owner.user.id

    # A second one finds nobody, and is no act.
    assert :ok = MemberRun.free(ctx.owner, seen)
    assert [%Entry{} = entry] = freed()
    assert entry.actor_id == ctx.owner.user.id
    assert entry.subject_id == ctx.work_item.id
    name = Accounts.User.short_name(ctx.scope.user.email)
    said = "Freed work item ##{ctx.work_item.number} from #{name}"
    assert sentence(ctx, entry) == said

    # The Activity page says so, and names nobody once their account is deleted.
    path = ~p"/#{ctx.owner.organisation}/audit-log"
    {:ok, page, _html} = ctx.conn |> log_in_user(ctx.owner.user) |> live(path)
    assert render_async(page) =~ said
    assert {:ok, _deleted} = Accounts.delete_user(ctx.scope)
    assert sentence(ctx, entry) == "Freed work item ##{ctx.work_item.number} from Former member"
  end

  test "a free is refused where another member has the work item now", ctx do
    ctx = in_build!(ctx)
    id = ctx.scope.user.id
    %{scope: other} = member_fixture(ctx.owner)
    seen = %{stored(ctx.work_item) | member_id: other.user.id}

    # Also where the page showed nobody.
    for seen <- [seen, %{seen | member_id: nil}] do
      assert {:error, {:work_item_taken, %{member_id: ^id}}} = MemberRun.free(ctx.owner, seen)
    end

    assert stored(ctx.work_item).member_id == id
    assert stored(ctx.queued).state == :handed_over
    assert freed() == []
  end

  test "a free asks the right again under the lock", ctx do
    ctx = in_build!(ctx)
    seen = stored(ctx.work_item)
    %{scope: scope, membership: membership} = member_fixture(ctx.owner)

    # Suspended once the free has the lock on the work item.
    once_locked(fn -> {:ok, _} = Organisations.suspend_member(ctx.owner, membership.id) end)
    assert {:error, :forbidden} = MemberRun.free(scope, seen)
    assert stored(ctx.work_item).member_id == ctx.scope.user.id
    assert freed() == []
  end

  # Calls `act` once, after the first query that locks a work item for a change.
  defp once_locked(act) do
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measures, %{query: query}, _config ->
        if query =~ ~r/FROM "work_items".*FOR UPDATE/s do
          :telemetry.detach(handler)
          act.()
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  test "a free after an undo of the take in writes no entry", ctx do
    work_item = waiting!(ctx.owner)
    with_member!(work_item, ctx.scope.user)
    seen = stored(work_item)
    assert {:ok, _undone} = WorkItems.undo(ctx.owner, seen)

    assert :ok = MemberRun.free(ctx.owner, seen)
    assert freed() == []
  end

  defp freed do
    Repo.all(from e in Entry, where: fragment("?->>'freed' = 'true'", e.details))
  end

  defp sentence(ctx, entry),
    do: Core.sentence(:"work_item.take_in", entry, Audit.names(ctx.owner, [entry]))

  test "a free keeps what the sessions that ended gave", ctx do
    ctx = in_round_two!(ctx)
    assert :ok = MemberRun.free(ctx.owner, stored(ctx.work_item))

    assert {%{workflow: "implement-changes", round: 2},
            %{"review-changes" => "changes-requested"}} = next_run!(ctx)
  end

  test "nobody cancels the run, also as a page read it before", ctx do
    ctx = in_build!(ctx)
    run = record(ctx.queued)
    refute Runs.Cancel.cancellable?(run)

    for scope <- [ctx.owner, ctx.scope],
        run <- [run, %{run | member_id: nil, member_since: nil}] do
      assert {:error, :not_running} = Runs.cancel(scope, run)
    end

    assert record(ctx.queued) == run
    assert %{state: :handed_over} = stored(ctx.queued)
    assert stored(ctx.work_item).member_id == ctx.scope.user.id
    assert [] = Repo.all(from e in Entry, where: e.action == "run.cancel")
    assert %{"next" => "end"} = session_ends!(ctx, ctx.run_id, 2, @passed)
  end

  test "the run that goes on names the change request that the member's run named", ctx do
    leaves = [
      &(&1 |> hand_back(&1.work_item) |> back!()),
      &(:ok = MemberRun.free(&1.owner, stored(&1.work_item)))
    ]

    for leave <- leaves do
      ctx = in_build!(ctx)

      %{id: named} =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.owner.organisation.id,
          write_path: "sale-price"
        )

      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^ctx.queued.id),
          set: [named_change_request_id: named]
        )

      leave.(ctx)
      assert [_left, %{state: :waiting} = next] = stage_runs(ctx.work_item, build())
      assert next.named_change_request_id == named
      assert {:named, named} in WritableChanges.sources(next)
    end
  end

  test "the run that goes on reads the comment that the member's run was started with", ctx do
    leaves = [
      &(&1 |> hand_back(&1.work_item) |> back!()),
      &(:ok = MemberRun.free(&1.owner, stored(&1.work_item)))
    ]

    for leave <- leaves do
      ctx = in_build!(ctx)
      {_change_request, comment} = Apiary.DeliveryFixtures.named_comment_fixture(ctx.queued)

      # Another comment, which the member's run read with no act of a member.
      read =
        Repo.insert!(%{
          comment
          | id: nil,
            key: "c2",
            acted_at: nil,
            acted_work_item_id: nil,
            handled_at: DateTime.utc_now()
        })

      leave.(ctx)
      assert [_left, %{state: :waiting} = next] = stage_runs(ctx.work_item, build())
      work_item = stage(ctx.work_item)
      assert [%{note: "Round the tax too."}] = Comments.named_notes(work_item, next)
      assert Comments.named_notes(work_item, stored(ctx.queued)) == []
      assert stored(read).acted_dispatch_run_id == ctx.queued.id
    end
  end

  # The run that a member's Request changes queues after `work_item`'s run asked for a look.
  defp asked_again!(ctx, work_item) do
    work_item = end_run!(work_item, understood_result())
    opts = [expect_stage: work_item.stage_id]

    assert {:ok, _work_item} =
             Stages.request_changes(ctx.owner, work_item, "Leave out the invoice", nil, opts)

    newest_run(work_item)
  end

  test "a run that a member gave back uses up none of its entry's runs", ctx do
    for leave <- [
          &(&1 |> hand_back(&2) |> back!()),
          &(:ok = MemberRun.free(&1.owner, stored(&2)))
        ] do
      work_item = waiting!(ctx.owner)
      assert %{"run" => %{"run_id" => _id}} = ctx |> take(work_item) |> signed!(200)
      leave.(ctx, work_item)

      # The run in its place is the first of three: one more is left after this one.
      assert %DispatchRun{attempt: 3, of: 4} = asked_again!(ctx, work_item)
    end
  end

  test "a machine's run that ended released counts for its entry", ctx do
    work_item = waiting!(ctx.owner)

    {:ok, _next} =
      Repo.transact(fn ->
        newest_run(work_item)
        |> Ecto.Changeset.change(state: :ended, end_cause: :released)
        |> Repo.update!()
        |> Dispatches.requeue_for_hand_back()
      end)

    assert %DispatchRun{attempt: 3, of: 3} = asked_again!(ctx, work_item)
  end

  describe "beside a run of another process of the work item" do
    @starts [
      %{
        "id" => "resolve-conflicts",
        "workflow" => "resolve-conflicts",
        "when" => %{"event" => "change.conflicted"}
      },
      %{
        "id" => "triage-review",
        "workflow" => "triage-review",
        "when" => %{"feedback" => "new"}
      }
    ]

    # The member's run of Build.
    defp has!(ctx, :stage) do
      ctx = in_build!(ctx)
      starts_fixture(ctx.owner.workspace, @starts)
      ctx
    end

    # The member's run of the process that starts on feedback, which a member started with
    # a comment; Build's run ended.
    defp has!(ctx, :comment) do
      %{work_item: work_item, runs: [build_run]} = in_targets!(ctx.owner, ["acme/shop"])
      starts_fixture(ctx.owner.workspace, @starts)
      ended!(build_run)
      queued = starts!(work_item, "triage-review")
      {_change_request, comment} = Apiary.DeliveryFixtures.named_comment_fixture(queued)
      member_run_fixture(ctx.scope, work_item: work_item, queued: queued)
      Map.merge(ctx, %{work_item: work_item, queued: queued, comment: comment})
    end

    defp starts!(work_item, process) do
      {:ok, run} =
        Repo.transact(fn -> Stages.queue_fact_run(stage(work_item), start_id(process)) end)

      run
    end

    defp ended!(run),
      do: run |> Ecto.Changeset.change(state: :ended, end_cause: :superseded) |> Repo.update!()

    defp leaves!(ctx, :hand_back), do: ctx |> hand_back(ctx.work_item) |> back!()
    defp leaves!(ctx, :free), do: :ok = MemberRun.free(ctx.owner, stored(ctx.work_item))

    # The runs of the work item that wait.
    defp waiting(ctx) do
      Repo.all(
        from d in DispatchRun,
          where: d.work_item_id == ^ctx.work_item.id and d.state == :waiting,
          order_by: d.attempt
      )
    end

    for {left, how} <- [{"handed back", :hand_back}, {"freed", :free}],
        {name, start} <- [{"a stage's", :stage}, {"a comment's", :comment}] do
      test "#{name} run, #{left}, goes on while that run waits, and after it ended", ctx do
        for over? <- [false, true] do
          ctx = has!(ctx, unquote(start))
          conflict = starts!(ctx.work_item, "resolve-conflicts")
          if over?, do: ended!(conflict)
          leaves!(ctx, unquote(how))

          assert [next] = Enum.reject(waiting(ctx), &(&1.id == conflict.id))
          place = [:stage_id, :list_entry_id, :target_id, :named_change_request_id]
          assert Map.take(next, place) == Map.take(stored(ctx.queued), place)
          assert next.attempt == conflict.attempt + 1

          if comment = ctx[:comment],
            do: assert(stored(comment).acted_dispatch_run_id == next.id)
        end
      end

      test "#{name} run, #{left}, is not queued again behind a newer run of its place", ctx do
        ctx = has!(ctx, unquote(start))
        queued = stored(ctx.queued)

        newer =
          Repo.insert!(%{
            queued
            | id: nil,
              run_id: Ecto.UUID.generate(),
              attempt: queued.attempt + 1,
              of: queued.of + 1,
              state: :waiting
          })

        leaves!(ctx, unquote(how))
        assert Enum.map(waiting(ctx), & &1.id) == [newer.id]
      end
    end
  end

  test "the close of the work item ends the run", ctx do
    ctx = in_build!(ctx)
    assert {:ok, _closed} = Moves.close(ctx.owner, stage(ctx.work_item))

    assert %{state: :closed, member_id: nil} = stored(ctx.work_item)
    assert %{state: :ended, end_cause: :closed} = stored(ctx.queued)

    assert %Run{state: "cancelled", reason: "closed", released_at: nil, exit_state: nil} =
             record(ctx.queued)

    assert [_one] = stage_runs(ctx.work_item, build())
  end

  test "the deletion of the member's account ends the run", ctx do
    ctx = in_build!(ctx)
    waiting = waiting!(ctx.owner)
    with_member!(waiting, ctx.scope.user)

    assert {:ok, _deleted} = Accounts.delete_user(ctx.scope)
    assert %{member_id: nil} = stored(waiting)
    assert %{state: :ended, end_cause: :released} = stored(ctx.queued)
    assert %Run{state: "cancelled", reason: nil, cancel_requested_by_id: nil} = record(ctx.queued)
    assert freed() == []
    assert [_released, %{state: :waiting} = next] = stage_runs(ctx.work_item, build())
    assert %{workflow: "implement-changes"} = next

    # What its sessions gave counts, as for a hand back.
    assert "plan-the-build" in counted(ctx)
  end

  describe "an open page of the run shows its end" do
    setup ctx do
      ctx = in_build!(ctx)
      run = record(ctx.queued)
      conn = log_in_user(ctx.conn, ctx.owner.user)
      path = ~p"/#{ctx.owner.organisation}/#{ctx.owner.workspace}/runs/#{run.number}"
      {:ok, page, _html} = live(conn, path)
      refute render(page) =~ "handed back"
      Map.merge(ctx, %{page: page, run: run})
    end

    test "with why, where the member handed it back", ctx do
      assert :ok = MemberRun.hand_back(ctx.scope, ctx.work_item)
      assert render(ctx.page) =~ "handed back"
      refute has_element?(ctx.page, "#run-cancel")
      refute has_element?(ctx.page, "#run-cancelled")
    end

    test "with who freed it, where it was taken back", ctx do
      assert :ok = MemberRun.free(ctx.owner, stored(ctx.work_item))
      assert has_element?(ctx.page, "#run-state", "Cancelled")
      refute render(ctx.page) =~ "handed back"
      name = Accounts.User.short_name(ctx.owner.user.email)
      assert has_element?(ctx.page, "#run-reason", "freed by #{name}")
      refute has_element?(ctx.page, "#run-why")
      refute has_element?(ctx.page, "#run-cancelled")
    end
  end
end

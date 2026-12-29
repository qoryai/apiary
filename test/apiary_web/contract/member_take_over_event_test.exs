defmodule ApiaryWeb.Contract.MemberTakeOverEventTest do
  # `POST /v1/work-items/take` with `cancel_run` of a work item whose run on a machine is
  # one of a process that an event, feedback or a start besides the take in started
  # (`Apiary.Facts.Starter.taken_over/1`), not a stage's run: the run that takes its place
  # is the member's, and a hand back gives it to a machine. Not async: the stubs of the
  # run API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.DispatchedRunsFixtures, only: [handed_over: 4, walked_claim: 2]
  import Apiary.MemberRunsFixtures, only: [member_run_fixture: 2]
  import Apiary.NodesFixtures, only: [pool_fixture: 1]
  import Apiary.OrganisationsFixtures

  import Apiary.StagesFixtures,
    only: [
      end_run_of_queue!: 3,
      live_stage_run!: 1,
      start_id: 1,
      starts_fixture: 2,
      starts_fixture: 3
    ]

  import Apiary.WorkItemsFixtures, only: [understood_result: 0]
  import ApiaryWeb.MemberCalls

  alias Apiary.ChangeRequests.Link
  alias Apiary.{Dispatches, Repo, Runs, Stages, WorkItems}
  alias Apiary.Dispatches.{DispatchRun, MemberRun}
  alias Apiary.Facts.{Fact, MemberStart}
  alias Apiary.Nodes.Node
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItemProcess
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @explore "st_r79kph11eg"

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
    {work_item, change_request} = at_build_gate!(owner)

    %{
      owner: owner,
      scope: scope,
      key: login(scope),
      pool_key: enrolled_key_fixture(owner, pool_fixture(owner)).access_key,
      work_item: work_item,
      change_request: change_request
    }
  end

  defp event!(ctx, kind, changes \\ %{}),
    do: change_event!(ctx.work_item, ctx.change_request, kind, changes)

  defp stage(ctx), do: Stages.at_row(stored(ctx.work_item))

  defp request_changes!(ctx) do
    {:ok, _work_item} =
      Stages.request_changes(ctx.owner, stage(ctx), "Round the total up.", nil,
        expect_stage: build()
      )
  end

  # "Run again" on a comment from outside; its record.
  defp comment!(ctx) do
    event!(ctx, "change.review_commented", %{comment: @comment})
    fact = Repo.one!(from f in Fact, where: f.kind == "change.review_commented")

    {:ok, _work_item} =
      WorkItems.round_on_comment(ctx.owner, stage(ctx), fact.id, expect_stage: build())

    fact
  end

  # The run of the process `process` that waits, on a machine.
  defp on_machine!(ctx, process) do
    id = start_id(process)
    assert [queued] = Enum.filter(waiting(ctx), &(&1.list_entry_id == id))
    read!(queued, process)
    %{run: %Run{}} = handed_over(ctx.owner, ctx.pool_key, queued, %{})
    queued
  end

  defp take_over!(ctx, queued) do
    yes = %{"cancel_run" => queued.run_id}
    assert %{"waits_for" => "run"} = ctx |> take(ctx.work_item, yes) |> signed!(200)
    assert %DateTime{} = record(queued).cancel_requested_at
  end

  # The exit of the machine's cancelled run, as its gateway sends it.
  defp stopped!(queued),
    do: end_run_of_queue!(stored(queued), nil, %{state: "cancelled", exit_state: "cancelled"})

  # The run of the process `process` on a machine, which the member then takes over and
  # which ends.
  defp taken_over!(ctx, process) do
    queued = on_machine!(ctx, process)
    take_over!(ctx, queued)
    stopped!(queued)
    queued
  end

  # The run in place of `queued`, which the member's takes give, and that a hand back
  # gives to a machine.
  defp goes_on!(ctx, process, queued) do
    assert %{"waits_for" => "harness"} = ctx |> take(ctx.work_item) |> signed!(200)
    next = next!(ctx, queued)

    read!(next, process)
    assert %{"run" => run} = ctx |> take(ctx.work_item) |> signed!(200)
    assert run["run_id"] == next.run_id
    assert record(next).member_id == ctx.scope.user.id
    works!(ctx, next, process)

    hand_back!(ctx)
    claimed!(ctx, next!(ctx, next))
    next
  end

  # The first session of the member's run is of the process `workflow`: the run has work.
  defp works!(ctx, run, workflow) do
    base = if workflow == "resolve-conflicts", do: "conflicted", else: "current"
    first = %{"session" => 0, "state" => nil, "reason" => nil, "base" => base}

    assert %{"next" => "session", "workflow" => ^workflow} =
             ctx |> run_post(run.run_id, "/next-session", first, 0) |> signed!(200)
  end

  # The one run that waits, which came after `queued` for the same start.
  defp next!(ctx, queued) do
    assert [next] = waiting(ctx)
    assert next.attempt == queued.attempt + 1
    same = [:list_entry_id, :trigger, :started_by, :target_id, :named_change_request_id]
    assert Map.take(next, same) == Map.take(queued, same)
    next
  end

  defp waiting(ctx), do: ctx |> runs() |> Enum.filter(&(&1.state == :waiting))

  defp runs(ctx),
    do: Repo.all(from d in DispatchRun, where: d.work_item_id == ^ctx.work_item.id)

  defp hand_back!(ctx) do
    back = %{"version" => 1, "time" => body_time()}
    path = "/v1/work-items/#{ctx.work_item.public_id}/hand-back"
    assert member_post(ctx, path, back).status == 204
    assert stored(ctx.work_item).member_id == nil
  end

  defp claim(ctx), do: walked_claim(ctx.pool_key, Dispatches.now())

  defp claimed!(ctx, %DispatchRun{id: id}),
    do: assert({:ok, %{run: %DispatchRun{id: ^id}}} = claim(ctx))

  for {name, kind, process} <- [
        {"a conflict with the base branch", "change.conflicted", "resolve-conflicts"},
        {"failed checks", "change.checks_failed", "fix-checks"}
      ] do
    test "a machine's run for #{name} is the member's to start again", ctx do
      event!(ctx, unquote(kind))
      goes_on!(ctx, unquote(process), taken_over!(ctx, unquote(process)))
    end

    test "a machine's run for #{name} is started again by a hand back", ctx do
      event!(ctx, unquote(kind))
      queued = taken_over!(ctx, unquote(process))
      hand_back!(ctx)
      claimed!(ctx, next!(ctx, queued))
    end
  end

  test "a machine's run for feedback is the member's to start again", ctx do
    request_changes!(ctx)
    goes_on!(ctx, "triage-review", taken_over!(ctx, "triage-review"))
  end

  test "a machine's run for feedback is started again by a hand back", ctx do
    request_changes!(ctx)
    queued = taken_over!(ctx, "triage-review")
    hand_back!(ctx)
    claimed!(ctx, next!(ctx, queued))
  end

  test "a machine's run for a comment from outside is the member's, with the comment", ctx do
    fact = comment!(ctx)
    queued = taken_over!(ctx, "triage-review")
    next = next!(ctx, queued)
    assert Repo.reload!(fact).acted_dispatch_run_id == next.id

    read!(next, "triage-review")
    assert %{"run" => _run} = ctx |> take(ctx.work_item) |> signed!(200)
    assert "Round the tax too." in notes(ctx, next)
    works!(ctx, next, "triage-review")
  end

  # "Start a run" on a comment from outside on a change request linked to the work item: the
  # run that waits, and the comment's record.
  defp linked_comment!(ctx) do
    linked =
      Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.owner.organisation.id,
        adapter_id: ctx.work_item.adapter_id,
        collection: ctx.change_request.collection,
        write_path: "sale-price"
      )

    Repo.insert!(%Link{
      organisation_id: ctx.work_item.organisation_id,
      workspace_id: ctx.work_item.workspace_id,
      work_item_id: ctx.work_item.id,
      change_request_id: linked.id,
      evidence: :member
    })

    change_event!(ctx.work_item, linked, "change.review_commented", %{comment: @comment})
    fact = Repo.one!(from f in Fact, where: f.change_request_id == ^linked.id)

    {:ok, _work_item} =
      WorkItems.named_round(ctx.owner, stage(ctx), fact.id, expect_stage: build())

    assert [%{named_change_request_id: id} = queued] = waiting(ctx)
    assert id == linked.id
    {queued, fact}
  end

  test "a machine's run for a comment on a linked change request is the member's, with both",
       ctx do
    {_waits, _fact} = linked_comment!(ctx)
    queued = live_stage_run!(ctx.work_item)
    take_over!(ctx, queued)
    stopped!(queued)
    next = next!(ctx, queued)
    assert [%{note: "Round the tax too."}] = Stages.run_notes(stage(ctx), next)
  end

  describe "a comment that a member's run was started with, once the run is" do
    defp started_on!(ctx, :linked), do: linked_comment!(ctx)

    defp started_on!(ctx, :own) do
      fact = comment!(ctx)
      assert [queued] = waiting(ctx)
      {queued, fact}
    end

    # The member's run of the feedback process, in its first session.
    defp has!(ctx, %{named_change_request_id: id} = queued) when is_binary(id),
      do: member_run_fixture(ctx.scope, work_item: ctx.work_item, queued: queued)

    defp has!(ctx, queued) do
      read!(queued, "triage-review")
      assert %{"run" => _run} = ctx |> take(ctx.work_item) |> signed!(200)
      works!(ctx, queued, "triage-review")
    end

    defp leaves!(ctx, :hand_back), do: hand_back!(ctx)
    defp leaves!(ctx, :free), do: :ok = MemberRun.free(ctx.owner, stored(ctx.work_item))

    # The one run that reads the comment `fact`, which waits, and which handles it.
    defp read_once!(ctx, fact) do
      triage = start_id("triage-review")
      assert [next] = Enum.filter(waiting(ctx), &(&1.list_entry_id == triage))
      assert Repo.reload!(fact).acted_dispatch_run_id == next.id
      # A move without a note is among them.
      notes = for %{note: note} when note != nil <- Stages.run_notes(stage(ctx), next), do: note
      assert notes == ["Round the tax too."]

      next |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()
      end_run_of_queue!(stored(next), understood_result(), %{})
      refute Enum.any?(waiting(ctx), &(&1.list_entry_id == triage))
    end

    for {name, how} <- [{"handed back", :hand_back}, {"freed", :free}] do
      for {whose, start} <- [{"the work item's", :own}, {"a linked", :linked}] do
        test "#{name}, goes to one more run, on #{whose} change request", ctx do
          {queued, fact} = started_on!(ctx, unquote(start))
          has!(ctx, queued)
          leaves!(ctx, unquote(how))
          next!(ctx, queued)
          read_once!(ctx, fact)
        end
      end

      test "#{name}, goes to one more run also once the work item moved", ctx do
        {queued, fact} = linked_comment!(ctx)
        has!(ctx, queued)
        opts = [expect_stage: build()]
        {:ok, _moved} = Stages.move(ctx.owner, stage(ctx), @explore, nil, opts)
        leaves!(ctx, unquote(how))
        # Its run is of the stage that the work item is at now.
        assert [%{stage_id: @explore}] = Enum.filter(waiting(ctx), & &1.list_entry_id)
        read_once!(ctx, fact)
      end
    end
  end

  # The notes that the run reads.
  defp notes(ctx, run) do
    read = ctx |> run_get(run.run_id, "/work-item") |> signed!(200)
    Enum.map(read["notes"], & &1["note"])
  end

  test "a start from the menu that a machine runs is the member's too", ctx do
    {:ok, _work_item} =
      Stages.member_start(ctx.owner, stage(ctx), start_id("fix-checks"), expect_stage: build())

    goes_on!(ctx, "fix-checks", taken_over!(ctx, "fix-checks"))
  end

  test "a start by the result of another process is the member's too", ctx do
    work_item = stage(ctx)
    [build_run | _rest] = runs(ctx)
    started_by = %{"run" => build_run.run_id, "process" => start_id("resolve-conflicts")}
    checks = start_id("fix-checks")

    {:ok, _run} =
      Repo.transact(fn ->
        :ok = MemberStart.open_process(work_item, checks, started_by, DateTime.utc_now())
        Stages.queue_fact_run(work_item, checks, cause: {:process, started_by})
      end)

    goes_on!(ctx, "fix-checks", taken_over!(ctx, "fix-checks"))
  end

  test "a conflict that a session found, with no event, is the member's too", ctx do
    event!(ctx, "change.checks_failed")
    checks = on_machine!(ctx, "fix-checks")
    found = %{session: 0, state: nil, reason: nil, base: "conflicted"}
    assert Stages.next_session(checks, found) == :end
    end_run_of_queue!(stored(checks), nil, %{state: "completed", exit_state: "completed"})

    queued = taken_over!(ctx, "resolve-conflicts")
    assert %{trigger: :event, started_by: started_by} = queued
    refute Map.has_key?(started_by, "fact")

    # It goes before the run of the failed checks, which waits again.
    assert [again, next] = Enum.sort_by(waiting(ctx), & &1.attempt)

    assert {again.list_entry_id, next.list_entry_id} ==
             {checks.list_entry_id, queued.list_entry_id}

    read!(again, "fix-checks")
    read!(next, "resolve-conflicts")
    assert %{"run" => %{"run_id" => run_id}} = ctx |> take(ctx.work_item) |> signed!(200)
    assert run_id == next.run_id
    works!(ctx, next, "resolve-conflicts")
  end

  test "a start from the menu that waits while the member takes the stage's run over stays",
       ctx do
    %{work_item: work_item, runs: [queued]} = in_targets!(ctx.owner, ["acme/shop"])
    ctx = %{ctx | work_item: work_item}
    fix = %{"id" => "fix-checks", "workflow" => "fix-checks", "when" => %{"feedback" => "new"}}
    starts_fixture(ctx.owner.workspace, [fix])
    %{run: %Run{}} = handed_over(ctx.owner, ctx.pool_key, queued, %{})
    checks = start_id("fix-checks")
    {:ok, _work_item} = Stages.member_start(ctx.owner, stage(ctx), checks, expect_stage: build())

    take_over!(ctx, queued)
    stopped!(queued)
    assert [%DispatchRun{list_entry_id: ^checks}] = waiting(ctx)
    assert MemberStart.open_entries(work_item.id) == [checks]
  end

  describe "the start run of a change request taken in" do
    setup ctx do
      starts = [
        %{
          "id" => "triage-review",
          "workflow" => "triage-review",
          "when" => %{"feedback" => "new"}
        }
      ]

      starts_fixture(ctx.owner.workspace, starts, "triage-review")

      # The adapter lists its targets, so a run may write to a change request of one.
      adapter = from(n in Node, where: n.id == ^ctx.work_item.adapter_id)
      {1, _rows} = Repo.update_all(adapter, set: [targets: true])

      seen =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.owner.organisation.id,
          adapter_id: ctx.work_item.adapter_id,
          collection: ctx.change_request.collection,
          write_path: "sale-price"
        )

      {:ok, work_item} = WorkItems.take_in_change_request(ctx.owner, seen.public_id)
      %{work_item: work_item}
    end

    test "is the member's, while it picked no stage", ctx do
      goes_on!(ctx, "triage-review", taken_over!(ctx, "triage-review"))
    end

    test "is over once it picked the stage: the stage's run is the member's", ctx do
      queued = on_machine!(ctx, "triage-review")
      picked = %{"verdict" => "passed", "stage" => %{"id" => build(), "reason" => "It is built."}}
      report = %{session: 0, state: nil, reason: nil}
      assert {:session, _first} = Stages.next_session(queued, report)

      {:ok, _version} =
        Stages.Artifacts.push_json({:run, queued}, stage(ctx), "verdict", picked, stage_id: nil)

      assert Stages.next_session(queued, %{report | session: 1, state: "succeeded"}) == :end
      assert [%DispatchRun{list_entry_id: nil, stage_id: stage_id} = started] = waiting(ctx)
      assert stage_id == build()

      take_over!(ctx, queued)
      stopped!(queued)
      assert waiting(ctx) == [started]

      read!(started, "plan-the-build")
      assert %{"run" => %{"run_id" => run_id}} = ctx |> take(ctx.work_item) |> signed!(200)
      assert run_id == started.run_id
    end
  end

  test "a take over that repeats queues one run", ctx do
    event!(ctx, "change.conflicted")
    queued = on_machine!(ctx, "resolve-conflicts")
    for _again <- 1..2, do: take_over!(ctx, queued)
    assert %{"waits_for" => "run"} = ctx |> take(ctx.work_item) |> signed!(200)
    stopped!(queued)

    for _again <- 1..2,
        do: assert(%{"waits_for" => "harness"} = ctx |> take(ctx.work_item) |> signed!(200))

    next!(ctx, queued)
  end

  test "an event that cleared meanwhile queues none", ctx do
    event!(ctx, "change.conflicted")
    queued = on_machine!(ctx, "resolve-conflicts")
    event!(ctx, "change.conflicted", %{state: :cleared})
    take_over!(ctx, queued)
    assert waiting(ctx) == []

    # One that clears after the take over ends the run that waits.
    event!(ctx, "change.checks_failed")
    checks = on_machine_again!(ctx, queued)
    take_over!(ctx, checks)
    assert [%DispatchRun{id: id}] = waiting(ctx)
    event!(ctx, "change.checks_failed", %{state: :cleared})
    assert %{state: :ended, end_cause: :superseded} = Repo.get!(DispatchRun, id)
    stopped!(checks)

    body = ctx |> take(ctx.work_item) |> signed!(200)
    refute Map.has_key?(body, "run") or Map.has_key?(body, "waits_for")
    assert waiting(ctx) == []
  end

  # The rows of the process `process` of the work item, live and ended.
  defp rows(ctx, process) do
    Repo.all(
      from p in WorkItemProcess,
        where: p.work_item_id == ^ctx.work_item.id and p.process_id == ^start_id(process)
    )
  end

  test "a run whose event cleared leaves its process stopped, and no take starts the stage",
       ctx do
    event!(ctx, "change.conflicted")
    queued = on_machine!(ctx, "resolve-conflicts")
    event!(ctx, "change.conflicted", %{state: :cleared})
    before = runs(ctx) |> length()
    take_over!(ctx, queued)
    stopped!(queued)
    assert [%{stage_state: :escalated}] = rows(ctx, "resolve-conflicts")

    for _again <- 1..2 do
      body = ctx |> take(ctx.work_item) |> signed!(200)
      refute Map.has_key?(body, "run") or Map.has_key?(body, "waits_for")
      hand_back!(ctx)
    end

    assert length(runs(ctx)) == before
    assert %{stage_state: :at_gate, stage_id: stage_id} = stage(ctx)
    assert stage_id == build()
  end

  # The process Resolve conflicts, whose run on a machine failed, run again for a new event:
  # the run that waits.
  defp run_again!(ctx) do
    event!(ctx, "change.conflicted")
    failed = %{state: "failed", exit_state: "failed", outcome_state: "failed"}
    end_run_of_queue!(stored(on_machine!(ctx, "resolve-conflicts")), nil, failed)
    assert [%{stage_state: :escalated}] = rows(ctx, "resolve-conflicts")
    event!(ctx, "change.conflicted", %{state: :cleared})
    event!(ctx, "change.conflicted", %{key: "1b2c3d4e5f60"})
    assert [again] = waiting(ctx)
    assert [%{start_run_id: id, stage_state: :running}] = rows(ctx, "resolve-conflicts")
    assert id == again.id
    again
  end

  for {name, on_machine?} <- [{"taken over", true}, {"taken and handed back", false}] do
    test "a stopped process that runs again, #{name}, ends once its event clears", ctx do
      again = run_again!(ctx)

      if unquote(on_machine?) do
        on_machine!(ctx, "resolve-conflicts")
        take_over!(ctx, again)
        stopped!(again)
      else
        read!(again, "resolve-conflicts")
        assert %{"run" => _run} = ctx |> take(ctx.work_item) |> signed!(200)
        works!(ctx, again, "resolve-conflicts")
        hand_back!(ctx)
      end

      next = next!(ctx, again)
      assert [%{start_run_id: id, ended_at: nil}] = rows(ctx, "resolve-conflicts")
      assert id == next.id
      event!(ctx, "change.conflicted", %{state: :cleared, key: "1b2c3d4e5f60"})
      assert [%{ended_at: %DateTime{}}] = rows(ctx, "resolve-conflicts")
      assert waiting(ctx) == []
    end
  end

  # The exit of the run `queued` on a machine, as its gateway sends it.
  defp exits!(queued, state, reason, changes \\ %{}) do
    run = Repo.update!(Ecto.Changeset.change(record(queued), changes))
    exit = %{"state" => state, "reason" => reason, "exit_code" => 1}
    Apiary.RunEventsFixtures.event_fixture(run, 9, "run.exited", exit)
    {:ok, _run} = Apiary.Runs.Projector.project(run)
  end

  test "a stopped process that runs again, paused at a usage limit, ends once its event clears",
       ctx do
    again = run_again!(ctx)
    on_machine!(ctx, "resolve-conflicts")
    exits!(again, "paused", "model_key_limit")
    assert [%DispatchRun{continues_id: id} = continuation] = waiting(ctx)
    assert id == again.id

    read!(continuation, "resolve-conflicts")
    assert %{"run" => _run} = ctx |> take(ctx.work_item) |> signed!(200)
    hand_back!(ctx)
    assert [%DispatchRun{continues_id: nil}] = waiting(ctx)

    event!(ctx, "change.conflicted", %{state: :cleared, key: "1b2c3d4e5f60"})
    assert [%{ended_at: %DateTime{}}] = rows(ctx, "resolve-conflicts")
    assert waiting(ctx) == []
  end

  test "a stopped process that runs again goes on in the run queued for its missing image",
       ctx do
    again = run_again!(ctx)
    on_machine!(ctx, "resolve-conflicts")
    image = "registry.example.com/acme/env@sha256:" <> String.duplicate("3b9d", 16)
    exits!(again, "failed", "image_missing", %{configured_image: image})

    assert [%DispatchRun{image_requeue: true} = next] = waiting(ctx)
    assert [%{start_run_id: id, ended_at: nil}] = rows(ctx, "resolve-conflicts")
    assert id == next.id
  end

  test "a member's run that ends without a result stops its process and keeps the gate", ctx do
    event!(ctx, "change.conflicted")
    assert [queued] = waiting(ctx)
    read!(queued, "resolve-conflicts")
    assert %{"run" => _run} = ctx |> take(ctx.work_item) |> signed!(200)
    works!(ctx, queued, "resolve-conflicts")

    ended = %{"session" => 1, "state" => "failed", "reason" => "agent_exited"}
    ended = Map.put(ended, "base", "conflicted")

    assert %{"next" => "end"} =
             ctx |> run_post(queued.run_id, "/next-session", ended) |> signed!(200)

    outcome = %{"state" => "failed", "reason" => "agent_exited"}
    assert run_post(ctx, queued.run_id, "/end", outcome).status == 204

    assert [%{stage_state: :escalated}] = rows(ctx, "resolve-conflicts")
    assert %{stage_state: :at_gate} = stage(ctx)
    refute Stages.paused?(stage(ctx))

    decision = (ctx |> take(ctx.work_item) |> signed!(200))["decision"]
    assert %{"kind" => "stopped"} = decision
    labels = Enum.map(decision["acts"], & &1["label"])
    assert "resolve-conflicts again" in labels
    refute "Approve" in labels
  end

  # The run of fix-checks on a machine, once the member's conflict run is over and they
  # handed the work item back.
  defp on_machine_again!(ctx, stopping) do
    stopped!(stopping)
    hand_back!(ctx)
    on_machine!(ctx, "fix-checks")
  end

  test "a hand back before the machine's run ended leaves its place to a machine", ctx do
    event!(ctx, "change.conflicted")
    queued = on_machine!(ctx, "resolve-conflicts")
    take_over!(ctx, queued)
    hand_back!(ctx)
    next = next!(ctx, queued)

    # The run that stops holds the place until its end.
    read!(next, "resolve-conflicts")
    assert claim(ctx) == {:ok, :none}
    stopped!(queued)
    claimed!(ctx, next)
  end

  test "a cancel in the browser alone queues none", ctx do
    event!(ctx, "change.conflicted")
    queued = on_machine!(ctx, "resolve-conflicts")
    {:ok, _cancelled} = Runs.cancel(ctx.owner, record(queued))
    stopped!(queued)
    assert waiting(ctx) == []
  end

  test "a cancel in the browser ends a start from the menu, also with a take over after it",
       ctx do
    checks = start_id("fix-checks")
    {:ok, _work_item} = Stages.member_start(ctx.owner, stage(ctx), checks, expect_stage: build())
    queued = on_machine!(ctx, "fix-checks")
    assert MemberStart.open_entries(ctx.work_item.id) == [checks]
    {:ok, _cancelled} = Runs.cancel(ctx.owner, record(queued))
    assert MemberStart.open_entries(ctx.work_item.id) == []

    take_over!(ctx, queued)
    stopped!(queued)
    assert waiting(ctx) == []
  end
end

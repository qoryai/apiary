defmodule Apiary.OverviewTest do
  # The figures of a workspace's Overview (`Apiary.Overview`). Where a work item stands is
  # `Apiary.WorkItems.StandingTest`'s; this holds what the rows and the graphs say. Not
  # async: the instance's pool is the instance's.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.DeliveryFixtures
  import Apiary.DispatchedRunsFixtures, only: [workspace_gateway!: 1]
  import Apiary.ModelKeysFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [run_fixture: 1]
  import Apiary.RunListFixtures, only: [queue_run!: 3]
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Overview, Processes}
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Run, SessionRecord}
  alias Apiary.Stages.{Escalation, Session}
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}

  @moduletag needs: [:workflow_model, :factory]

  @read "st_r79kph11eg"
  @draft "st_d0000000d1"
  @reply "st_y0000000y1"
  @check "st_c0000000c1"
  @reply_process "pr_y0000000y1"

  # Noon of a day, in UTC.
  @today ~D[2026-11-20]
  @noon ~U[2026-11-20 12:00:00.000000Z]

  setup do
    %{scope: scope} = sign_up_fixture()
    save!(scope, document([stage(@read, "Read"), stage(@draft, "Draft")]))
    %{scope: scope}
  end

  defp save!(scope, document),
    do: {:ok, _version} = Processes.save(scope, scope.workspace, document)

  # The stages of the process that starts at take in, and a process that a member starts.
  defp document(stages, name \\ "Answer a comment") do
    %{
      "schema" => "qory.process/v2",
      "machine" => "default",
      "processes" => [
        %{
          "id" => "pr_d0000000d1",
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => stages
        },
        %{
          "id" => @reply_process,
          "name" => name,
          "start" => %{"member" => true},
          "stages" => [stage(@reply, "Reply"), stage(@check, "Check")]
        }
      ]
    }
  end

  defp stage(id, name) do
    %{
      "id" => id,
      "name" => name,
      "inputs" => [],
      "sequence" => [%{"workflow" => "write-draft"}],
      "outputs" => [%{"type" => "proposal", "required" => true}],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }
  end

  defp at(date \\ @today, time), do: DateTime.new!(date, Time.from_iso8601!(time <> ":00.000000"))
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

  # A live work item in a stage, with no run.
  defp live!(scope, stage_id, state, updated_at \\ nil) do
    work_item = work_item_fixture(scope)
    end_runs!(work_item)
    :ok = update_work_item!(work_item.id, stage_id: stage_id, stage_state: state)
    if updated_at, do: touched!(work_item, updated_at)
    work_item
  end

  defp touched!(%WorkItem{id: id}, at),
    do:
      Repo.update_all(from(p in WorkItemProcess, where: p.work_item_id == ^id),
        set: [updated_at: at]
      )

  defp finished!(scope, from, to, fields \\ []) do
    work_item = live!(scope, @draft, :done)

    :ok =
      update_work_item!(
        work_item.id,
        [state: :closed, taken_in_at: from, closed_at: to] ++ fields
      )

    work_item
  end

  # A run of `work_item` from `from` to `to`, with the fields of `fields` and a session
  # record for each of `sessions`, `{workflow, from, to, cost}`.
  defp run!(scope, work_item, from, to, fields \\ [], sessions \\ []) do
    {queued, fields} = Keyword.pop(fields, :queued, stage_id: @draft)
    run = run_fixture(scope)
    attempt = System.unique_integer([:positive, :monotonic])

    row =
      queue_run!(scope, run,
        work_item: work_item,
        attempt: attempt,
        of: attempt,
        queued: queued
      )

    row |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended) |> Repo.update!()

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^run.id),
        set: Keyword.merge([state: "completed", started_at: from, exited_at: to], fields)
      )

    for {{workflow, from, to, cost}, number} <- Enum.with_index(sessions, 1) do
      Repo.insert!(%SessionRecord{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: run.id,
        dispatch_run_id: row.id,
        work_item_id: work_item.id,
        session_number: number,
        stage_id: row.stage_id,
        workflow: workflow,
        started_at: from,
        ended_at: to,
        cost_usd: cost && Decimal.new(cost)
      })
    end

    run
  end

  defp days(scope, zone \\ "Etc/UTC", today \\ @today), do: Overview.days(scope, today, zone)
  defp work(scope, zone \\ "Etc/UTC"), do: Overview.work(scope, @today, zone)
  defp lists(scope, now \\ DateTime.utc_now()), do: Overview.lists(scope, now)

  defp named(%WorkItem{} = w),
    do: %{id: w.public_id, number: w.number, title: w.title, test: w.test}

  defp day(%{days: days}, date), do: Enum.find(days, &(&1.date == date))
  defp equal?(a, b), do: Decimal.equal?(a, Decimal.new(b))

  describe "with no work" do
    test "is empty, and every figure is a zero or nothing", %{scope: scope} do
      assert Overview.empty?(scope)

      assert lists(scope) == %{
               waiting: %{count: 0, rows: []},
               progress: %{count: 0, rows: []},
               stopped: [],
               done: %{rows: [], more?: false}
             }

      days = days(scope)
      assert length(days.days) == 14
      assert hd(days.days).date == ~D[2026-11-07]
      assert List.last(days.days).date == @today

      for day <- days.days do
        assert %{cost: nil, runs: 0, failed: 0, done: 0, agents: nil, waiting: nil} = day
      end

      assert %{
               cost: nil,
               runs: 0,
               failed: 0,
               done: 0,
               cost_per_done: nil,
               to_done: nil,
               agents: nil,
               waiting: nil,
               without_cost: []
             } = days

      # Every stage has its bar, and a process that did not run has none.
      empty = %{kind: :stage, seconds: 0, runs: 0, cost: nil, workflows: []}

      assert work(scope) == [
               Map.merge(empty, %{key: @read, name: "Read"}),
               Map.merge(empty, %{key: @draft, name: "Draft"})
             ]
    end

    test "a work item, a live test one too, or a run ends empty?", %{scope: scope} do
      test!(live!(scope, @draft, :at_gate))
      refute Overview.empty?(scope)

      %{scope: other} = sign_up_fixture()
      assert Overview.empty?(other)
      run_fixture(other)
      refute Overview.empty?(other)
    end

    test "a test that passed, still live, leaves it empty, until it runs again", ctx do
      %{scope: scope} = ctx
      {:ok, work_item} = Apiary.WorkItems.take_in_test(scope, "Hi! Where are you running?")
      refute Overview.empty?(scope)

      # The built-in harness gives no result, and the work item stays live.
      assert %{state: :exploring} = end_run!(work_item, nil)
      assert Overview.empty?(scope)
      assert %{waiting: %{rows: []}, progress: %{rows: []}, stopped: []} = lists(scope)

      queued_run!(work_item)
      refute Overview.empty?(scope)
    end

    test "a test that failed does not leave it empty, and one that ended does", %{scope: scope} do
      {:ok, work_item} = Apiary.WorkItems.take_in_test(scope, "Hi! Where are you running?")
      end_run!(work_item, nil, %{state: "failed", exit_state: "failed", reason: "crashed"})
      refute Overview.empty?(scope)
      assert [%{work_item: %{test: true}}] = lists(scope).waiting.rows

      :ok = update_work_item!(work_item.id, state: :closed, closed_at: @noon)
      assert Overview.empty?(scope)
      run_fixture(scope)
      refute Overview.empty?(scope)
    end

    test "a finished test that passed is not in Done", %{scope: scope} do
      {:ok, work_item} = Apiary.WorkItems.take_in_test(scope, "Hi! Where are you running?")
      end_run!(work_item, nil)
      finish = [stage_id: @draft, stage_state: :done, state: :closed, closed_at: @noon]
      :ok = update_work_item!(work_item.id, finish)
      assert lists(scope).done.rows == []

      # As any other where its run did not pass.
      Repo.update_all(from(r in Run, where: r.workspace_id == ^scope.workspace.id),
        set: [state: "lost"]
      )

      assert [%{work_item: %{test: true}}] = lists(scope).done.rows
    end
  end

  # Makes the work item a test one, as a trial's is: it has no source.
  defp test!(work_item) do
    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [
          test: true,
          connection_id: nil,
          adapter_id: nil,
          item_id: nil,
          external_ref: nil,
          url: nil,
          collection_title: "Test work"
        ]
      )

    %{work_item | test: true}
  end

  describe "waiting" do
    test "each work item once, for what came first, the oldest first", %{scope: scope} do
      [t1, t2, t3, t4] = for minutes <- [40, 30, 20, 10], do: ago(minutes * 60)
      approve = live!(scope, @draft, :at_gate, t2)
      add = live!(scope, @draft, :waiting_inputs, t3)
      decide = live!(scope, @draft, :escalated, t4)
      escalation!(decide, t1)

      # Approve first, then a process beside the stage that asks.
      both = live!(scope, @read, :escalated, t4)
      escalation!(both, t4)
      reply_row!(both, :waiting_answers, t3)

      assert %{count: 4, rows: rows} = lists(scope).waiting

      assert [
               %{ask: {:decide, "Draft"}, since: ^t1},
               %{ask: {:approve, "Draft"}, since: ^t2},
               %{since: ^t3},
               %{since: ^t3}
             ] = rows

      assert Enum.map(rows, & &1.work_item) |> Enum.take(2) == [named(decide), named(approve)]

      # Its questions are in no file.
      assert Enum.find(rows, &(&1.work_item == named(both))).ask == {:answer, nil}
      assert Enum.find(rows, &(&1.work_item == named(add))).ask == {:add, "Draft"}
    end

    test "counts all, a test one too, as the sidebar does, and shows five", %{scope: scope} do
      [first | rest] = for n <- 7..1//-1, do: live!(scope, @draft, :at_gate, ago(n * 60))
      all = [test!(first) | rest]
      assert %{count: 7, rows: rows} = lists(scope).waiting
      assert Enum.map(rows, & &1.work_item) == all |> Enum.take(5) |> Enum.map(&named/1)
      assert hd(rows).work_item.test

      assert Apiary.WorkItems.count_waiting_on(scope) == 7
      assert length(Apiary.WorkItems.list_work_items(scope, view: :you).rows) == 7
    end

    test "says how many questions are open", %{scope: scope} do
      work_item = asked!(scope)
      assert [%{ask: {:answer, 1}, work_item: named}] = lists(scope).waiting.rows
      assert named == named(work_item)
    end
  end

  # A work item whose run at Explore asked one question.
  defp asked!(scope) do
    work_item = taken_in_fixture(scope)
    asked_run = work_item |> live_stage_run!() |> asked_before!()
    path = unreadable_questions!(scope, work_item, asked_run)
    File.rename!(path <> ".away", path)
    end_runs!(work_item)
    :ok = update_work_item!(work_item.id, stage_id: @draft, stage_state: :waiting_answers)
    work_item
  end

  defp reply_row!(work_item, state, updated_at) do
    Repo.insert!(%WorkItemProcess{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      process_id: @reply_process,
      stage_id: @reply,
      stage_state: state,
      stage_round: 1,
      updated_at: updated_at
    })
  end

  defp escalation!(work_item, at) do
    version =
      Processes.current(Repo.get!(Apiary.Organisations.Workspace, work_item.workspace_id))

    Repo.insert!(%Escalation{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      process_version_id: version.id,
      stage_id: @draft,
      round: 1,
      cause: :run_stopped,
      inserted_at: at
    })
  end

  describe "in progress" do
    test "what each does, the newest start first", %{scope: scope} do
      member = live!(scope, @draft, :running)
      at = ago(600)

      :ok = update_work_item!(member.id, member_id: scope.user.id, member_since: at)

      working = live!(scope, @draft, :running)
      run = live_stage_run!(working)
      started = Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id).started_at

      Repo.insert!(%SessionRecord{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.id),
        dispatch_run_id: run.id,
        session_number: 1,
        workflow: "check-draft"
      })

      assert %{count: 2, rows: [first, second]} = lists(scope).progress

      assert first == %{
               work_item: named(working),
               stage: "Draft",
               doing: {:workflow, "check-draft"},
               since: started
             }

      assert %{stage: "Draft", since: ^at, doing: {:member, %{id: id}}} = second
      assert id == scope.user.id
      assert second.work_item == named(member)
    end

    test "one whose run waits its turn is queued", %{scope: scope} do
      ready_pool!(scope, ago(5))
      work_item = live!(scope, @draft, :running)
      run = queued_run!(work_item)
      lists = lists(scope)

      assert lists.progress == %{
               count: 1,
               rows: [
                 %{
                   work_item: named(work_item),
                   stage: "Draft",
                   doing: :queued,
                   since: run.queued_at
                 }
               ]
             }

      assert lists.stopped == []
    end
  end

  describe "in progress, at a wait for somebody else" do
    test "another system, with the change request it waits for by its name, since it waits",
         ctx do
      %{scope: scope} = ctx
      %{work_item: work_item, since: since} = handed_over!(scope, "Release", state: :open)

      assert lists(scope).progress.rows == [
               %{
                 work_item: named(work_item),
                 stage: "Release",
                 since: since,
                 doing:
                   {:result,
                    %{
                      label: "31",
                      noun: %{one: "offer", other: "offers"},
                      url: "https://code.example.com/31",
                      artifact: nil
                    }}
               }
             ]

      assert lists(scope).waiting.count == 0
    end

    test "another system, with the stage alone where nothing there has an address", ctx do
      handed_over!(ctx.scope, "Send", state: :open, url: nil, external_ref: nil)
      assert [%{stage: "Send", doing: nil}] = lists(ctx.scope).progress.rows
    end

    test "another person, with the stage, and that person only where they hold it", ctx do
      %{scope: scope} = ctx
      %{user: other} = member_fixture(scope)
      at = ago(600)
      work_item = live!(scope, @draft, :at_gate, at)
      :ok = update_work_item!(work_item.id, owner_id: other.id)

      assert %{waiting: %{count: 0}, progress: %{count: 1, rows: [row]}} = lists(scope)
      assert row == %{work_item: named(work_item), stage: "Draft", doing: nil, since: at}

      held = ago(300)
      :ok = update_work_item!(work_item.id, member_id: other.id, member_since: held)

      assert [%{stage: "Draft", doing: {:member, %{id: id}}, since: ^held}] =
               lists(scope).progress.rows

      assert id == other.id
      reader = workspace_scope(other, scope.workspace)
      assert %{waiting: %{count: 1}, progress: %{count: 0}} = lists(reader)
    end
  end

  # A work item at the gate of `stage`, the last one, which its change request passes once
  # another system reports it accepted, with the fields of `change`.
  defp handed_over!(scope, stage, change) do
    last = "st_h0000000h1"
    document = document([stage(@read, "Read"), Map.put(stage(last, stage), "hands_over", true)])
    save!(scope, document)
    work_item = taken_in_fixture(scope)
    run = live_stage_run!(work_item)
    end_runs!(work_item)
    target_candidate!(work_item)
    %{adapter_id: adapter_id, collection_external_ref: place} = WorkItem.target(work_item)

    kinds = [
      %{"kind" => "change.accepted", "label" => "Accepted"},
      %{"kind" => "change.closed", "label" => "Closed"}
    ]

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^adapter_id),
        set: [
          event_kinds: kinds,
          change_kinds: ["offer"],
          change_nouns: %{"offer" => %{"one" => "offer", "other" => "offers"}}
        ]
      )

    row =
      change_request_fixture(
        work_item,
        Keyword.merge(
          [
            adapter_id: adapter_id,
            collection: place,
            change_kind: "offer",
            external_ref: "31",
            url: "https://code.example.com/31"
          ],
          change
        )
      )

    version_fixture(artifact_fixture(work_item, "proposal", "main"), 1,
      writer: :run,
      run_id: run.id,
      delivery: if(row.url, do: :delivered, else: :sent),
      delivery_adapter_id: adapter_id,
      delivery_collection_ref: place,
      change_request_id: row.id
    )

    since = ago(900)
    :ok = update_work_item!(work_item.id, stage_id: last, stage_state: :at_gate)
    touched!(work_item, since)
    %{work_item: work_item, since: since}
  end

  test "every live work item stands in one list, in every state, for every reader", ctx do
    %{scope: scope} = ctx
    %{user: other} = member_fixture(scope)
    gone = "st_g0000000g1"
    states = Apiary.Processes.Version.stage_states()

    # Each state of the place, at the first stage, a later one, one that the process no
    # longer has and none, alone and with each state of a process beside it.
    for stage <- [@read, @draft, gone, nil],
        state <- if(stage, do: states, else: [nil]),
        beside <- [nil | states -- [:done]] do
      work_item = live!(scope, stage || @read, state || :running)
      unless stage, do: Repo.delete_all(place(work_item))
      if beside, do: reply_row!(work_item, beside, ago(60))
      work_item
    end

    # A run that waits, one that works, a member, a stop in Qory, and a wait outside.
    live!(scope, @draft, :running) |> queued_run!()
    live!(scope, @draft, :running) |> live_stage_run!()
    held = live!(scope, @draft, :at_gate)
    :ok = update_work_item!(held.id, member_id: other.id, member_since: ago(60))
    scope |> taken_in_fixture() |> end_run!(nil, %{exit_fault_from: "qory"})
    test!(live!(scope, @draft, :at_gate))
    handed_over!(scope, "Release", state: :open)

    all = Repo.aggregate(from(w in WorkItem, where: w.state == :exploring), :count)
    assert all > 150
    reader = workspace_scope(other, scope.workspace)
    # With no machine the run that waits is stopped; then its machine is silent.
    assert all == listed(scope) and all == listed(reader)
    ready_pool!(scope, ago(600))
    assert all == listed(scope) and all == listed(reader)
  end

  # How many live work items the lists hold: a silent machine's row holds those that wait
  # for it.
  defp listed(scope) do
    %{waiting: waiting, progress: progress, stopped: stopped} = lists(scope)

    stopped =
      Enum.sum_by(stopped, fn
        %{why: {:waits, n}} -> n
        %{subject: {:work_item, _}} -> 1
      end)

    waiting.count + progress.count + stopped
  end

  defp place(%WorkItem{id: id}), do: from(p in WorkItemProcess, where: p.work_item_id == ^id)

  # A run of the work item's stage that waits for a machine.
  defp queued_run!(work_item) do
    run = live_stage_run!(work_item)

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
        set: [state: "pending", started_at: nil]
      )

    run |> Ecto.Changeset.change(state: :waiting) |> Repo.update!()
  end

  defp ready_pool!(scope, seen_at) do
    workspace_gateway!(scope)
    pool = pool_fixture(scope)
    _key = enrolled_key_fixture(scope, pool)
    instance_fixture(pool, seen_at: seen_at)
    pool
  end

  describe "stopped" do
    test "a fault in Qory, since it stopped", %{scope: scope} do
      work_item = scope |> taken_in_fixture() |> end_run!(nil, %{exit_fault_from: "qory"})
      at = Repo.one!(from e in Escalation, where: e.work_item_id == ^work_item.id).inserted_at
      lists = lists(scope)

      assert lists.stopped == [
               %{subject: {:work_item, named(work_item)}, why: :paused, since: at}
             ]

      assert lists.waiting.count == 0
    end

    test "no machine for its stage, since its run waits", %{scope: scope} do
      work_item = live!(scope, @draft, :running)
      run = queued_run!(work_item)

      assert lists(scope).stopped == [
               %{
                 subject: {:work_item, named(work_item)},
                 why: {:no_machine, "Draft"},
                 since: run.queued_at
               }
             ]
    end

    test "a silent machine, once for all that waits for it, and not in progress", %{scope: scope} do
      at = ago(600)
      pool = ready_pool!(scope, at)
      for _n <- 1..2, do: scope |> live!(@draft, :running) |> queued_run!()
      lists = lists(scope)
      assert [%{subject: {:node, %{id: id}}, why: {:waits, 2}, since: ^at}] = lists.stopped
      assert id == pool.id
      assert lists.progress.count == 0
    end

    test "a provider whose key was refused, since its first run waits", %{scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "anthropic",
          name: "Example keys",
          keys: [%{value_id: "main", value: "sk-ant-example-main"}]
        })

      key = run_key!(scope, key_value!(provider, "main"))
      ready_pool!(scope, ago(5))

      runs =
        for _n <- 1..2 do
          scope
          |> live!(@draft, :running)
          |> queued_run!()
          |> Ecto.Changeset.change(model_provider_ids: [provider.id])
          |> Repo.update!()
        end

      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)
      since = runs |> Enum.map(& &1.queued_at) |> Enum.min(DateTime)
      lists = lists(scope, now)

      assert [%{subject: {:provider, %{id: id}}, why: :new_key, since: ^since}] = lists.stopped
      assert id == provider.id
      # The run that had the key is there; the two that wait are not.
      refute Enum.any?(lists.progress.rows, &(&1.doing == :queued))
    end
  end

  describe "done" do
    test "the finished work items, the newest first, eight and whether there are more", ctx do
      %{scope: scope} = ctx

      all =
        for n <- 1..9,
            do: finished!(scope, at("08:00"), DateTime.add(@noon, -n, :minute))

      # Closed by a person: not done. A test one is.
      by_hand = finished!(scope, at("08:00"), @noon, closed_by_id: scope.user.id)
      all = [test!(hd(all)) | tl(all)]

      done = lists(scope).done
      assert done.more?
      assert Enum.map(done.rows, & &1.work_item) == all |> Enum.take(8) |> Enum.map(&named/1)
      refute named(by_hand) in Enum.map(done.rows, & &1.work_item)

      assert %{result: nil, at: at} = hd(done.rows)
      assert at == DateTime.add(@noon, -1, :minute)
    end

    test "its result is the change request it opened, the accepted one first", %{scope: scope} do
      work_item = finished!(scope, at("08:00"), @noon)

      for {ref, state, minute} <- [{"7", :accepted, 1}, {"8", :closed, 2}] do
        change_request_fixture(work_item,
          external_ref: ref,
          state: state,
          url: "https://forge.example.com/changes/#{ref}",
          opened_at: at("09:0#{minute}"),
          ended_at: at("10:00")
        )
      end

      version_fixture(artifact_fixture(work_item, "proposal", "main"), 1)

      assert [%{result: result}] = lists(scope).done.rows

      assert result == %{
               label: "7",
               noun: nil,
               url: "https://forge.example.com/changes/7",
               artifact: nil
             }
    end

    test "else the newest version of an output of its last stage", %{scope: scope} do
      work_item = finished!(scope, at("08:00"), @noon)
      proposal = artifact_fixture(work_item, "proposal", "main")
      version_fixture(proposal, 1)
      %{public_id: version_id} = version_fixture(proposal, 2)
      # Not an output of the stage.
      version_fixture(artifact_fixture(work_item, "questions", "main"), 1)

      assert [%{result: result}] = lists(scope).done.rows

      assert result == %{
               label: "proposal",
               noun: nil,
               url: nil,
               artifact: %{
                 id: proposal.public_id,
                 version_id: version_id,
                 type: "proposal",
                 name: "main",
                 number: 2
               }
             }
    end
  end

  test "the lists are empty for who may not read the work items", %{scope: scope} do
    live!(scope, @draft, :at_gate)
    %{user: stranger} = sign_up_fixture().scope
    other = %{scope | user: stranger, membership: nil}
    assert lists(other).waiting == %{count: 0, rows: []}
  end

  describe "days/3" do
    test "a run counts on the day it started, by its cost, and as failed where it was", ctx do
      %{scope: scope} = ctx
      work_item = live!(scope, @draft, :running)
      yesterday = Date.add(@today, -1)
      from = at(yesterday, "23:30")
      run!(scope, work_item, from, at("00:30"), cost_usd: Decimal.new("1.50"))
      run!(scope, work_item, at("09:00"), at("09:10"), state: "failed", cost_usd: Decimal.new(2))
      run!(scope, work_item, at("09:00"), at("09:10"), state: "lost")
      # A person cancelled it.
      run!(scope, work_item, at("09:00"), at("09:10"), state: "cancelled")
      # A fault in Qory stopped it.
      run!(scope, work_item, at("09:00"), at("09:10"),
        state: "failed",
        node_id: pool_fixture(scope).id,
        exit_state: "failed",
        exit_reason: "harness_invalid",
        exit_fault_from: "qory"
      )

      # Before the fourteen days.
      run!(scope, work_item, at(~D[2026-11-06], "23:59"), nil)

      days = days(scope)
      assert %{runs: 5, failed: 2, done: 0} = days
      assert equal?(days.cost, "3.50")
      assert %{runs: 1, failed: 0, cost: cost} = day(days, yesterday)
      assert equal?(cost, "1.50")
      assert %{runs: 4, failed: 2} = day(days, @today)

      # In a zone ahead of UTC all of them are of the next day, the first one of the day
      # before the window too.
      days = days(scope, "Pacific/Auckland")
      assert %{runs: 5} = day(days, @today)
      assert %{runs: 1} = day(days, ~D[2026-11-07])
      assert days.runs == 6

      assert Enum.sum_by(work(scope, "Pacific/Auckland"), & &1.runs) == 6
      assert Enum.sum_by(work(scope), & &1.runs) == 5
    end

    test "a finished work item, its time shared into agents' and waiting, and its cost", ctx do
      %{scope: scope} = ctx
      yesterday = Date.add(@today, -1)

      # Ten hours, in which runs worked for two: two of them overlap, and one began before.
      one = finished!(scope, at("02:00"), @noon)
      run!(scope, one, at("01:30"), at("02:30"), cost_usd: Decimal.new(1))
      run!(scope, one, at("04:00"), at("05:00"), cost_usd: Decimal.new(2))
      run!(scope, one, at("04:30"), at("05:30"))
      # Its cost from before the fourteen days counts to it.
      run!(scope, one, at(~D[2026-10-01], "01:00"), at(~D[2026-10-01], "02:00"),
        cost_usd: Decimal.new(3)
      )

      # Two hours, with no run.
      finished!(scope, at(yesterday, "10:00"), at(yesterday, "12:00"))
      # Closed by a person.
      finished!(scope, at("02:00"), @noon, closed_by_id: scope.user.id)

      days = days(scope)
      hour = 3600
      assert %{done: 2, to_done: to_done, agents: agents, waiting: waiting} = days
      assert {to_done, agents, waiting} == {6 * hour, hour, 5 * hour}
      assert equal?(days.cost_per_done, 3)
      assert %{done: 1, agents: agents, waiting: waiting} = day(days, @today)
      assert {agents, waiting} == {2 * hour, 8 * hour}
      assert %{done: 1, agents: 0, waiting: 7200} = day(days, yesterday)
    end

    test "a run that its member handed back counts to when they left it", %{scope: scope} do
      work_item = finished!(scope, at("02:00"), @noon)

      left_run!(scope, work_item, at("04:00"), 45,
        reason: "released",
        released_at: at("04:45")
      )

      assert %{agents: 2700, waiting: 33_300} = days(scope)
      assert [_read, %{key: @draft, seconds: 2700}] = work(scope)
    end

    test "a freed run counts to when it was freed, once where another run overlaps it", ctx do
      %{scope: scope} = ctx
      work_item = finished!(scope, at("02:00"), @noon)
      left_run!(scope, work_item, at("04:00"), 60, cancel_requested_by_id: scope.user.id)
      run!(scope, work_item, at("04:30"), at("05:30"))
      # In part before the take in.
      left_run!(scope, work_item, at("01:30"), 60, cancel_requested_by_id: scope.user.id)

      assert %{agents: 7200, waiting: 28_800} = days(scope)
    end

    # A run that its member left after `minutes`, in its first session: no exit, but a
    # duration.
    defp left_run!(scope, work_item, from, minutes, fields) do
      member_run!(
        scope,
        work_item,
        from,
        [exited_at: nil, state: "cancelled", duration_ms: minutes * 60_000] ++ fields,
        [{"write-draft", from, nil, nil}]
      )
    end

    test "names a program that reports no cost, and not one that stopped before it did", ctx do
      %{scope: scope} = ctx
      work_item = live!(scope, @draft, :running)
      run = fn fields -> run!(scope, work_item, at("09:00"), at("09:10"), fields) end
      run.(runtime: "example-agent")
      run.(runtime: "example-agent", state: "failed")
      run.(runtime: "costly-agent", cost_usd: Decimal.new(1))
      run.(runtime: "costly-agent")
      run.(runtime: "stopped-agent", state: "failed")

      assert days(scope).without_cost == [%{program: "example-agent", runs: 2}]
    end
  end

  describe "work/3" do
    test "each stage's runs and time, with its workflows, the longest first", %{scope: scope} do
      work_item = live!(scope, @draft, :running)

      run!(scope, work_item, at("09:00"), at("10:00"), [], [
        {"write-draft", at("09:00"), at("09:10"), "1"},
        {"check-draft", at("09:10"), at("09:40"), "2"},
        {"write-draft", at("09:40"), at("09:45"), nil}
      ])

      # With no end, to the run's last sign of life; with no session, no time.
      run!(scope, work_item, at("11:00"), at("11:05"), [], [
        {"write-draft", at("11:00"), nil, nil}
      ])

      run!(scope, work_item, at("11:30"), at("11:35"),
        queued: [stage_id: @draft, workflow: "write-draft"]
      )

      # A run of no queue is in no stage.
      run_fixture(scope)

      assert [%{key: @read, runs: 0}, draft] = work(scope)
      assert %{key: @draft, name: "Draft", kind: :stage, seconds: 3000, runs: 3} = draft
      assert equal?(draft.cost, 3)

      assert [
               %{id: "check-draft", name: "check-draft", seconds: 1800, runs: 1},
               %{id: "write-draft", seconds: 1200, runs: 3, cost: cost}
             ] = draft.workflows

      assert equal?(cost, 1)
    end

    test "a member's time counts once, each session under its workflow", %{scope: scope} do
      work_item = live!(scope, @draft, :running)

      # Two sessions that ended before the run did, and a third that the end left unstarted.
      member_run!(scope, work_item, at("09:00"), [exited_at: at("10:05")], [
        {"write-draft", at("09:00"), at("09:20"), "session"},
        {"check-draft", at("09:20"), at("10:00"), "end"},
        {"fix-draft", at("10:00"), nil, nil}
      ])

      # Left by its member in the second session: no exit, but a duration.
      member_run!(
        scope,
        work_item,
        at("11:00"),
        [exited_at: nil, state: "cancelled", duration_ms: 15 * 60_000],
        [
          {"write-draft", at("11:00"), at("11:10"), "session"},
          {"check-draft", at("11:10"), nil, nil}
        ]
      )

      # Still running: its open session has no end yet.
      member_run!(scope, work_item, at("11:30"), [exited_at: nil, state: "running"], [
        {"write-draft", at("11:30"), nil, nil}
      ])

      assert [%{key: @read, runs: 0}, draft] = work(scope)
      assert %{key: @draft, seconds: 4500, runs: 3, cost: nil} = draft

      assert [
               %{id: "check-draft", seconds: 2700, runs: 2, cost: nil},
               %{id: "write-draft", seconds: 1800, runs: 3, cost: nil}
             ] = draft.workflows
    end

    # A run that a member has or had since `from`, with the fields of `fields` and a session
    # for each of `sessions`, `{workflow, from, to, next}`, `to` and `next` nil for an open one.
    defp member_run!(scope, work_item, from, fields, sessions) do
      run =
        run!(
          scope,
          work_item,
          from,
          from,
          [member_since: from, member_program: "claude"] ++ fields
        )

      %{dispatch_run_id: queued} = Repo.get!(Run, run.id)

      for {{workflow, from, to, next}, n} <- Enum.with_index(sessions, 1) do
        Repo.insert!(%Session{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          dispatch_run_id: queued,
          sequence: n,
          forager_session: to && n,
          stage_entry: n - 1,
          round: 1,
          workflow: workflow,
          state: to && "succeeded",
          response: next && %{"next" => next},
          inserted_at: from,
          updated_at: to || from
        })
      end
    end

    test "a segment and the Runs list narrowed to its workflow hold the same runs", ctx do
      %{scope: scope} = ctx
      work_item = live!(scope, @draft, :running)

      runs =
        for workflow <- ["write-draft", "check-draft"] do
          run!(scope, work_item, at("09:00"), at("09:10"), [], [
            {workflow, at("09:00"), at("09:05"), nil}
          ])
        end

      filters =
        Apiary.Runs.Filters.parse(
          %{"workflow" => "write-draft", "from" => "2026-11-07", "to" => "2026-11-20"},
          :runs
        )

      assert Apiary.Runs.matching_ids(scope, filters, Enum.map(runs, & &1.id)) ==
               [hd(runs).id]

      [_read, %{workflows: workflows}] = work(scope)
      assert Enum.find(workflows, &(&1.id == "write-draft")).runs == 1
    end

    test "a process beside the stages is one row after them", %{scope: scope} do
      work_item = live!(scope, @draft, :running)
      row = reply_row!(work_item, :running, @noon)

      # Its stages count to it, by its row or, started by itself, by its stage alone.
      run!(scope, work_item, at("09:00"), at("09:10"),
        queued: [stage_id: @reply, work_item_process_id: row.id]
      )

      run!(scope, work_item, at("09:00"), at("09:10"), queued: [stage_id: @check])

      assert [%{key: @read}, %{key: @draft, runs: 0}, process] = work(scope)

      assert %{key: @reply_process, name: "Answer a comment", kind: :process, runs: 2} =
               process
    end

    test "a renamed stage takes today's name, and a removed one keeps its last", %{scope: scope} do
      work_item = live!(scope, @draft, :running)
      run!(scope, work_item, at("09:00"), at("09:10"))
      run!(scope, work_item, at("09:00"), at("09:10"), queued: [stage_id: @read])
      run!(scope, work_item, at("09:00"), at("09:10"), queued: [stage_id: @reply])

      save!(scope, document([stage(@read, "Read"), stage(@draft, "Write")], "Answer"))
      new = "st_n0000000n1"
      document = document([stage(new, "Intake"), stage(@read, "Study")])
      save!(scope, Map.update!(document, "processes", &Enum.take(&1, 1)))

      assert [
               %{key: ^new, name: "Intake", kind: :stage, runs: 0},
               %{key: @read, name: "Study", kind: :stage, runs: 1},
               %{key: @reply_process, name: "Answer", kind: :removed, runs: 1},
               %{key: @draft, name: "Write", kind: :removed, runs: 1}
             ] = work(scope)
    end

    test "what ran only in a trial has its bar, and the bars add up to all that ran", ctx do
      %{scope: scope} = ctx
      work_item = live!(scope, @draft, :running)
      [only, process, started] = ["st_t0000000t1", "pr_t0000000t1", "st_t0000000t2"]

      document =
        [stage(@read, "Read"), stage(only, "Proofread")]
        |> document()
        |> Map.update!("processes", fn processes ->
          processes ++
            [
              %{
                "id" => process,
                "name" => "Translate",
                "start" => %{"member" => true},
                "stages" => [stage(started, "Translate it")]
              }
            ]
        end)

      {:ok, trial} = Processes.save(scope, scope.workspace, document, trial: true)

      for id <- [@read, @draft, @reply, only, started],
          do:
            run!(scope, work_item, at("09:00"), at("09:10"), [queued: [stage_id: id]], [
              {"write-draft", at("09:00"), at("09:10"), "1"}
            ])

      sums = fn bars ->
        {Enum.sum_by(bars, & &1.runs), Enum.sum_by(bars, & &1.seconds)}
      end

      bars = work(scope)

      assert [
               %{key: @read, kind: :stage},
               %{key: @draft, kind: :stage},
               %{key: ^only, name: "Proofread", kind: :stage, runs: 1},
               %{key: @reply_process, kind: :process},
               %{key: ^process, name: "Translate", kind: :process, runs: 1}
             ] = bars

      assert sums.(bars) == {5, 3000}

      {:ok, _dropped} = Processes.drop_trial(scope, trial)
      bars = work(scope)
      assert sums.(bars) == {5, 3000}
      assert ["Proofread", "Translate"] -- Enum.map(bars, & &1.name) == []
    end

    test "one stage alone", %{scope: scope} do
      save!(scope, document([stage(@read, "Read")]))
      assert [%{key: @read, name: "Read"}] = work(scope)
    end
  end

  test "a reported cost of nought is not none reported", %{scope: scope} do
    work_item = live!(scope, @draft, :running)

    run!(scope, work_item, at("09:00"), at("09:10"), [cost_usd: Decimal.new(0)], [
      {"write-draft", at("09:00"), at("09:10"), "0"}
    ])

    run!(scope, work_item, at(~D[2026-11-19], "09:00"), at(~D[2026-11-19], "09:10"))

    days = days(scope)
    assert equal?(days.cost, 0)
    assert equal?(day(days, @today).cost, 0)
    assert %{runs: 1, cost: nil} = day(days, ~D[2026-11-19])
    assert [%{cost: nil}, %{cost: cost, workflows: [%{cost: of_workflow}]}] = work(scope)
    assert equal?(cost, 0)
    assert equal?(of_workflow, 0)
  end

  test "a test work item's runs count nowhere", %{scope: scope} do
    work_item = finished!(scope, at("08:00"), @noon)
    run!(scope, work_item, at("09:00"), at("09:10"), cost_usd: Decimal.new(1), runtime: "example")
    test!(work_item)
    assert %{runs: 0, cost: nil, done: 0, without_cost: []} = days(scope)
    assert Enum.all?(work(scope), &(&1.runs == 0))
  end

  test "another workspace's data stays out", %{scope: scope} do
    fill!(scope, 1)
    %{scope: other} = sign_up_fixture()
    assert Overview.empty?(other)
    assert %{waiting: %{count: 0}, progress: %{count: 0}, stopped: [], done: done} = lists(other)
    assert done.rows == []
    assert %{runs: 0, done: 0, cost: nil, without_cost: []} = days(other)
    assert Enum.all?(work(other), &(&1.runs == 0))
  end

  test "the reads are the same few for one of each and for many", %{scope: scope} do
    ready_pool!(scope, ago(600))
    read = fn -> {lists(scope), days(scope), work(scope), Overview.empty?(scope)} end
    fill!(scope, 1)
    # The first read of the Qory harness's workflow names loads the files of its commit, and
    # `Apiary.Harnesses.Qory.Memo` keeps the names for every later test.
    Apiary.Stages.workflow_names(scope.workspace)
    few = queries(read)
    fill!(scope, 4)
    many = queries(read)

    assert many == few
    assert few <= 45
  end

  # `n` work items of each list, with runs.
  defp fill!(scope, n) do
    for _n <- 1..n do
      live!(scope, @draft, :at_gate)
      scope |> live!(@draft, :running) |> queued_run!()
      live_stage_run!(live!(scope, @draft, :running))
      done = finished!(scope, at("08:00"), @noon)
      version_fixture(artifact_fixture(done, "proposal", "main"), 1)

      run!(scope, done, at("09:00"), at("09:10"), [runtime: "example"], [
        {"write-draft", at("09:00"), at("09:05"), "1"}
      ])
    end
  end

  # How many queries `fun` sends to the database from this process.
  defp queries(fun) do
    parent = self()
    handler = "overview-queries-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, _meta, _config ->
        if self() == parent, do: send(parent, :query)
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler)
    end

    fn -> receive(do: (:query -> true), after: (0 -> nil)) end
    |> Stream.repeatedly()
    |> Enum.take_while(& &1)
    |> length()
  end
end

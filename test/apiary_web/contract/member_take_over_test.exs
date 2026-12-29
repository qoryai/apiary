defmodule ApiaryWeb.Contract.MemberTakeOverTest do
  # `POST /v1/work-items/take` of a work item whose run a machine has, with `cancel_run`,
  # and of a ticket that nobody took in (`Apiary.Dispatches.MemberRun`), signed with the key
  # of a log-in from the terminal, through the whole endpoint. Not async: the stubs of the
  # run API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]

  import Apiary.DispatchedRunsFixtures,
    only: [handed_over: 4, walked_claim: 2, workspace_gateway!: 1]

  import Apiary.NodesFixtures, only: [pool_fixture: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures, only: [end_run_of_queue!: 3, newest_run: 1]
  import Apiary.WorkItemsFixtures, only: [backlog_ticket_fixture: 2]
  import ApiaryWeb.MemberCalls

  alias Apiary.Audit.Entry
  alias Apiary.Dispatches.MemberRun
  alias Apiary.{Dispatches, Policy, Repo, Runs, Stages, WorkItems}
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{owner: owner, scope: scope, key: login(scope)}
  end

  defp pool_key!(ctx), do: enrolled_key_fixture(ctx.owner, pool_fixture(ctx.owner)).access_key

  # A work item whose run a machine runs.
  defp on_machine!(ctx) do
    work_item = waiting!(ctx.owner)
    queued = newest_run(work_item)
    %{run: run} = handed_over(ctx.owner, pool_key!(ctx), queued, %{})
    Map.merge(ctx, %{work_item: work_item, queued: queued, run: run})
  end

  # The exit of the machine's cancelled run, as its gateway sends it.
  defp stopped!(ctx) do
    end_run_of_queue!(stored(ctx.queued), nil, %{state: "cancelled", exit_state: "cancelled"})
  end

  defp cancels, do: Repo.all(from e in Entry, where: e.action == "run.cancel")

  describe "a run on a machine" do
    test "is cancelled for the person who agreed, who has the work item at once", ctx do
      ctx = on_machine!(ctx)
      run_id = ctx.queued.run_id
      assert ctx |> take(ctx.work_item) |> signed!(409) == active(ctx, run_id)

      yes = %{"cancel_run" => run_id}
      body = ctx |> take(ctx.work_item, yes) |> signed!(200)
      assert %{"waits_for" => "run"} = body
      refute Map.has_key?(body, "run")

      assert stored(ctx.work_item).member_id == ctx.scope.user.id
      assert %Run{state: "running", member_since: nil} = run = record(ctx.queued)
      assert %DateTime{} = run.cancel_requested_at
      assert run.cancel_requested_by_id == ctx.scope.user.id
      assert [%Entry{}] = cancels()

      # While it stops, with or without the yes; the cancel is one.
      for changes <- [%{}, yes] do
        assert %{"waits_for" => "run"} = ctx |> take(ctx.work_item, changes) |> signed!(200)
      end

      assert [%Entry{}] = cancels()

      # Its end escalates the stage, and the next take starts it again.
      stopped!(ctx)
      assert %{stage_state: :escalated} = Stages.at_row(stored(ctx.work_item))
      assert %{"waits_for" => "harness"} = ctx |> take(ctx.work_item, yes) |> signed!(200)

      next = newest_run(ctx.work_item)
      assert next.attempt == ctx.queued.attempt + 1
      read!(next, "explore-a-ticket")
      assert %{"run" => run} = ctx |> take(ctx.work_item, yes) |> signed!(200)
      assert run["run_id"] == next.run_id
      assert %{stage_state: :running} = Stages.at_row(stored(ctx.work_item))
    end

    test "that a pool only claimed is cancelled once it runs", ctx do
      work_item = waiting!(ctx.owner)
      queued = newest_run(work_item)
      _gateway = workspace_gateway!(ctx.owner)
      assert {:ok, %{run: %{id: id}}} = walked_claim(pool_key!(ctx), Dispatches.now())
      assert id == queued.id

      yes = %{"cancel_run" => queued.run_id}
      assert %{"waits_for" => "run"} = ctx |> take(work_item, yes) |> signed!(200)
      assert stored(work_item).member_id == ctx.scope.user.id
      assert record(queued).cancel_requested_at == nil
      assert cancels() == []

      # The run is not cancelled, so the person agrees again.
      assert ctx |> take(work_item) |> signed!(409) == active(ctx, queued.run_id)
    end

    test "is started again by a hand back too", ctx do
      ctx = on_machine!(ctx)
      yes = %{"cancel_run" => ctx.queued.run_id}
      assert %{"waits_for" => "run"} = ctx |> take(ctx.work_item, yes) |> signed!(200)
      stopped!(ctx)

      back = %{"version" => 1, "time" => body_time()}

      assert member_post(ctx, "/v1/work-items/#{ctx.work_item.public_id}/hand-back", back).status ==
               204

      assert %{state: :waiting} = newest_run(ctx.work_item)
      assert %{member_id: nil} = stored(ctx.work_item)
      assert %{stage_state: :running} = Stages.at_row(stored(ctx.work_item))
    end

    test "that ended by another cancel is a person's to start again", ctx do
      ctx = on_machine!(ctx)
      {:ok, _cancelled} = Runs.cancel(ctx.owner, ctx.run)
      stopped!(ctx)

      body = ctx |> take(ctx.work_item) |> signed!(200)
      assert %{"stage" => %{"state" => "escalated"}} = body
      refute Map.has_key?(body, "run") or Map.has_key?(body, "waits_for")
      assert newest_run(ctx.work_item).id == ctx.queued.id
    end

    test "is left as it is by any other id, by a refused take, and in another work item", ctx do
      ctx = on_machine!(ctx)
      other = in_targets!(ctx.owner, ["acme/shop"])

      for id <- [Ecto.UUID.generate(), hd(other.runs).run_id] do
        conn = take(ctx, ctx.work_item, %{"cancel_run" => id})
        assert signed!(conn, 409) == active(ctx, ctx.queued.run_id)
      end

      # Its id at a work item that no machine works on is not looked at.
      yes = %{"cancel_run" => ctx.queued.run_id}
      assert %{"run" => _run} = ctx |> take(other.work_item, yes) |> signed!(200)

      :ok = enforce!(ctx)
      conn = take(ctx, ctx.work_item, yes)
      assert signed!(conn, 409) == %{"error" => "enforced", "scope" => "workspace"}

      assert record(ctx.queued).cancel_requested_at == nil
      assert stored(ctx.work_item).member_id == nil
      assert cancels() == []

      assert ctx |> take(ctx.work_item, %{"cancel_run" => "not-an-id"}) |> signed!(400)
    end
  end

  defp active(ctx, run_id) do
    workspace = "#{ctx.owner.organisation.slug}/#{ctx.owner.workspace.slug}"
    %{"error" => "run_active", "run_id" => run_id, "workspace" => workspace}
  end

  defp enforce!(ctx) do
    {:ok, _workspace} = Policy.set_mode(ctx.owner, "enforce")
    :ok
  end

  describe "a ticket" do
    test "is taken in and given to the person, by its key and by its address", ctx do
      ticket = backlog_ticket_fixture(ctx.owner, %{key: "SHOP-12"})
      body = ctx |> take(nil, %{"ticket" => "SHOP-12"}) |> signed!(200)
      assert %{"waits_for" => "harness", "work_item" => %{"id" => id, "number" => number}} = body

      assert [%WorkItem{public_id: ^id, number: ^number} = work_item] = Repo.all(WorkItem)
      assert work_item.member_id == ctx.scope.user.id
      assert work_item.taken_in_by_id == ctx.scope.user.id
      assert work_item.item_id == ticket.id

      read!(newest_run(work_item), "explore-a-ticket")
      assert %{"run" => run} = ctx |> take(nil, %{"ticket" => ticket.url}) |> signed!(200)
      assert run["run_id"] == newest_run(work_item).run_id

      # Another member finds it taken.
      other = %{ctx | key: login(ctx.owner)}
      conn = take(other, nil, %{"ticket" => "SHOP-12"})
      assert %{"error" => "work_item_taken"} = signed!(conn, 409)
      assert length(Repo.all(WorkItem)) == 1
    end

    test "is not taken in where the workspace is set to Enforce, or the ticket is closed", ctx do
      closed = backlog_ticket_fixture(ctx.owner, %{key: "SHOP-13", state: :closed})
      conn = take(ctx, nil, %{"ticket" => closed.url})
      assert signed!(conn, 409) == %{"error" => "cannot_take_in", "reason" => "ticket_closed"}

      _ticket = backlog_ticket_fixture(ctx.owner, %{key: "SHOP-12"})
      :ok = enforce!(ctx)
      conn = take(ctx, nil, %{"ticket" => "SHOP-12"})
      assert signed!(conn, 409) == %{"error" => "enforced", "scope" => "workspace"}
      assert Repo.all(WorkItem) == []
    end

    test "whose work item ended is the browser's to take in again", ctx do
      ticket = backlog_ticket_fixture(ctx.owner, %{key: "SHOP-12"})
      {:ok, work_item} = WorkItems.take_in(ctx.owner, ticket.public_id)
      {:ok, _closed} = WorkItems.close(ctx.owner, work_item)

      assert ctx |> take(nil, %{"ticket" => "SHOP-12"}) |> signed!(409) ==
               %{"error" => "work_item_closed"}
    end

    test "with a key that two tickets have needs an address", ctx do
      tickets =
        for path <- ["acme/shop", "acme/site"] do
          backlog_ticket_fixture(ctx.owner, %{
            key: "#12",
            url: "https://forge.example.com/#{path}/issues/12",
            target_system: "forge.example.com",
            target_path: path,
            target_collection_external_ref: path
          })
        end

      urls = tickets |> Enum.map(& &1.url) |> Enum.sort()
      conn = take(ctx, nil, %{"ticket" => "#12"})
      assert signed!(conn, 409) == %{"error" => "several_tickets", "tickets" => urls}

      address = %{"system" => "forge.example.com", "path" => "acme/site"}
      conn = take(ctx, nil, %{"ticket" => "#12", "address" => address})
      assert %{"work_item" => %{"id" => id}} = signed!(conn, 200)
      assert Repo.get_by!(WorkItem, public_id: id).item_id == List.last(tickets).id
    end

    test "that two workspaces list needs one of them, by its name or an address", ctx do
      %{scope: second} = sign_up_fixture()
      %{token: token} = invitation_fixture(second, %{"email" => ctx.scope.user.email})
      {:ok, _membership} = Apiary.Organisations.accept_invitation(ctx.scope.user, token)
      url = "https://forge.example.com/acme/shop/issues/12"
      _ticket = backlog_ticket_fixture(ctx.owner, %{url: url})
      _ticket = backlog_ticket_fixture(second, %{url: url})

      names =
        for there <- [ctx.owner, second],
            do: "#{there.organisation.slug}/#{there.workspace.slug}"

      conn = take(ctx, nil, %{"ticket" => url})

      assert signed!(conn, 409) ==
               %{"error" => "several_workspaces", "workspaces" => Enum.sort(names)}

      name = List.last(names)
      conn = take(ctx, nil, %{"ticket" => url, "workspace" => name})
      assert %{"workspace" => ^name} = signed!(conn, 200)
    end

    test "is not found where no Backlog of the person has it", ctx do
      %{scope: elsewhere} = sign_up_fixture()
      _ticket = backlog_ticket_fixture(elsewhere, %{key: "SHOP-12"})

      for ticket <- ["SHOP-12", "SHOP-99", "%"] do
        conn = take(ctx, nil, %{"ticket" => ticket})
        assert signed!(conn, 404) == %{"error" => "not_found"}
      end

      for ticket <- ["", String.duplicate("a", 2049), 12] do
        assert ctx |> take(nil, %{"ticket" => ticket}) |> signed!(400)
      end
    end

    test "taken in through another request first is its work item", ctx do
      ticket = backlog_ticket_fixture(ctx.owner, %{key: "SHOP-12"})
      {:ok, work_item} = WorkItems.take_in(ctx.owner, ticket.public_id)
      {key, _seed} = ctx.key
      asked = %{runtime: "claude", address: nil, cancel_run: nil}

      assert {:error, {:taken_in, %WorkItem{id: id}}} =
               MemberRun.take_in(ctx.scope, ticket, key, asked)

      assert id == work_item.id
      assert stored(work_item).member_id == nil
    end
  end
end

defmodule ApiaryWeb.Contract.MemberWalkTest do
  # The whole way of a work item that a member has in a program on their computer, by the
  # calls that the program sends, each signed with the key of a log-in from the terminal:
  # from a take to the gate of a stage, and from a take over a hand back to a machine. Not
  # async: the stubs of the run API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures, only: [enrolled_key_fixture: 2]
  import Apiary.DispatchedRunsFixtures, only: [handed_over: 4]
  import Apiary.NodesFixtures, only: [pool_fixture: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures, only: [newest_run: 1]
  import Apiary.WorkItemsFixtures, only: [backlog_ticket_fixture: 2, confirmed_target!: 1]
  import ApiaryWeb.MemberCalls

  alias Apiary.Dispatches.Dispatch
  alias Apiary.{Repo, Stages}
  alias Apiary.Runs.{Event, Run}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @passed %{"verdict" => "passed"}
  @proposal %{
    "type" => "proposal",
    "files" => [
      %{
        "filename" => "proposal.md",
        "content_type" => "text/markdown",
        "content_base64" => Base.encode64("Read the price again at the checkout.")
      }
    ]
  }

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    :ok = save_build!(owner)
    %{owner: owner, scope: scope, key: login(scope)}
  end

  defp stage(work_item), do: Stages.at_row(stored(work_item))
  defp get!(ctx, run_id, path), do: ctx |> run_get(run_id, path) |> signed!(200)

  # The commit that the run pushed, as the program reports it.
  defp pushed!(ctx, run_id, address, session) do
    commit =
      run_id
      |> write_place()
      |> Map.merge(Map.take(address, ["system", "path"]))
      |> Map.put("commit", String.duplicate("c", 40))

    conn = run_post(ctx, run_id, "/pushed-commits", %{"repositories" => [commit]}, session)
    assert conn.status in [200, 201, 204], conn.resp_body
  end

  test "from a ticket to the gate of the stage after Explore, with no machine", ctx do
    _ticket = backlog_ticket_fixture(ctx.owner, %{key: "SHOP-12"})
    ticket = %{"ticket" => "SHOP-12"}

    # Explore: the harness is read, then the run is the member's.
    assert %{"waits_for" => "harness"} = ctx |> take(nil, ticket) |> signed!(200)
    [work_item] = Repo.all(WorkItem)
    work_item = confirmed_target!(work_item)
    read!(newest_run(work_item), "explore-a-ticket")

    assert %{"run" => %{"run_id" => explore_id, "session" => 1, "documents" => documents}} =
             ctx |> take(nil, ticket) |> signed!(200)

    assert documents["inputs"]["work_item"]["id"] == work_item.public_id
    assert %{"artifacts" => []} = get!(ctx, explore_id, "/artifacts")
    assert ctx |> run_post(explore_id, "/artifacts", @proposal) |> signed!(201)

    assert %{"next" => "end"} = session_ends!(ctx, explore_id, 1, @passed)
    assert run_post(ctx, explore_id, "/end", %{"state" => "succeeded"}).status == 204
    assert %{stage_state: :at_gate} = work_item = stage(work_item)

    # Nothing is due at a gate; the person has the work item on.
    body = ctx |> take(nil, ticket) |> signed!(200)
    assert %{"stage" => %{"state" => "at_gate"}} = body
    refute Map.has_key?(body, "run")
    assert work_item.member_id == ctx.scope.user.id

    # Build: two sessions of one run, whose end the program sends with no state.
    {:ok, _work_item} = Stages.approve(ctx.scope, work_item, nil, expect_stage: explore())
    [queued] = stage_runs(work_item, build())
    read!(queued, "plan-the-build")

    assert %{"stage" => %{"name" => "Build"}, "run" => %{"run_id" => build_id} = run} =
             ctx |> take(nil, ticket) |> signed!(200)

    address = run["documents"]["inputs"]["target"]["address"]
    assert %{"system" => _system, "path" => _path} = address

    assert %{"next" => "session", "session" => 2, "workflow" => "implement-changes"} =
             session_ends!(ctx, build_id, 1, @passed)

    pushed!(ctx, build_id, address, 2)
    assert %{"next" => "end"} = session_ends!(ctx, build_id, 2, @passed)

    # The program was closed and opened again: the take says that the end is due.
    assert %{"run" => %{"run_id" => ^build_id, "next_session" => %{"next" => "end"}}} =
             ctx |> take(nil, ticket) |> signed!(200)

    assert run_post(ctx, build_id, "/end", %{}, 2).status == 204
    assert %{stage_id: stage_id, stage_state: :at_gate} = stage(work_item)
    assert stage_id == build()

    # No machine had a part in it.
    refute Repo.exists?(Dispatch)
    refute Repo.exists?(Event)

    assert [%Run{}, %Run{}] =
             runs = Repo.all(from r in Run, order_by: r.number)

    assert Enum.all?(runs, &(&1.state == "completed" and Run.member?(&1)))
  end

  test "over a hand back to a machine, which goes on from the session that waits", ctx do
    %{work_item: work_item, runs: [queued]} = in_targets!(ctx.owner, ["acme/shop"])

    assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)
    assert run_id == queued.run_id
    assert %{"session" => 2} = session_ends!(ctx, run_id, 1, @passed)
    pushed!(ctx, run_id, %{"system" => "forge.example.com", "path" => "acme/shop"}, 2)

    back = %{"version" => 1, "time" => body_time()}
    conn = member_post(ctx, "/v1/work-items/#{work_item.public_id}/hand-back", back)
    assert conn.status == 204

    # A machine takes the second session's place.
    assert [_member_run, next] = stage_runs(work_item, build())
    assert %{state: :waiting, workflow: "implement-changes"} = next
    read!(next, "implement-changes")

    key = enrolled_key_fixture(ctx.owner, pool_fixture(ctx.owner)).access_key
    %{run: run} = handed_over(ctx.owner, key, next, %{})
    refute Run.member?(run)

    # While the machine has it, the member's program is told so, and its run stays over.
    assert ctx |> take(work_item) |> signed!(409) == %{
             "error" => "run_active",
             "run_id" => next.run_id,
             "workspace" => "#{ctx.owner.organisation.slug}/#{ctx.owner.workspace.slug}"
           }

    conn = run_post(ctx, run_id, "/verdict", @passed, 2)
    assert %{"error" => "run_ended"} = signed!(conn, 409)

    assert %{state: :handed_over} = stored(next)
    assert %{stage_state: :running, member_id: nil} = stage(work_item)
  end
end

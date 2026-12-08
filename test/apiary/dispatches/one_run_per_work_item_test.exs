defmodule Apiary.Dispatches.OneRunPerWorkItemTest do
  # One work item has one run claimed or handed over at a time (`Apiary.Dispatches.claim/4`,
  # `take_work_item/1`): a claim passes a waiting run whose work item has another run claimed or
  # handed over, leaves it waiting, and takes the next run of the queue; once the other run
  # ends, a claim takes it. Two claims at once: `OneRunPerWorkItemRacesTest`.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [handed_over: 4, walked_claim: 2, workspace_gateway!: 1]

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.DispatchRun

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    _gateway = workspace_gateway!(scope)
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{scope: scope, key: key}
  end

  defp queue!(work_item, take_in) do
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, take_in) end)
    run
  end

  defp run!(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)

  # A work item whose first take in has a run in `state`, :claimed or :handed_over, and
  # whose second take in has a run waiting: `{active, waiting}`.
  defp busy!(ctx, state) do
    work_item = work_item_fixture(ctx.scope)
    active = queue!(work_item, 1)

    id =
      case state do
        :claimed ->
          {:ok, %{run: %{id: id}}} = walked_claim(ctx.key, Dispatches.now())
          id

        :handed_over ->
          %{dispatch_run: %{id: id}} = handed_over(ctx.scope, ctx.key, active, %{})
          id
      end

    assert id == active.id
    assert run!(active).state == state

    waiting = queue!(work_item, 2)
    assert %DispatchRun{state: :waiting, end_cause: nil} = run!(waiting)
    {active, waiting}
  end

  for state <- [:claimed, :handed_over] do
    test "a run waits while another run of its work item is #{state}", ctx do
      {_active, waiting} = busy!(ctx, unquote(state))

      assert {:ok, :none} = walked_claim(ctx.key, Dispatches.now())
      assert %DispatchRun{state: :waiting, end_cause: nil} = run!(waiting)
    end
  end

  test "a claim passes the waiting run of a busy work item and takes the next run", ctx do
    {_active, waiting} = busy!(ctx, :handed_over)
    next = ctx.scope |> work_item_fixture() |> queue!(1)
    assert DateTime.before?(waiting.queued_at, next.queued_at)

    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(ctx.key, Dispatches.now())
    assert id == next.id
    assert %DispatchRun{state: :waiting, end_cause: nil} = run!(waiting)
  end

  # The check after the work item's lock: a run of the work item claimed by a claim that
  # committed after this claim's pick read the queue.
  test "the claim does not take a work item whose other run was claimed since its pick", ctx do
    {_active, waiting} = busy!(ctx, :claimed)
    assert {:ok, :busy} = Repo.transact(fn -> {:ok, Dispatches.take_work_item(waiting)} end)

    free = ctx.scope |> work_item_fixture() |> queue!(1)
    assert {:ok, :ok} = Repo.transact(fn -> {:ok, Dispatches.take_work_item(free)} end)
  end

  test "once the other run of its work item ends, a claim takes the waiting run", ctx do
    {active, waiting} = busy!(ctx, :handed_over)
    assert {:ok, :none} = walked_claim(ctx.key, Dispatches.now())

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^active.id),
        set: [state: :ended, end_cause: :run_ended]
      )

    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(ctx.key, Dispatches.now())
    assert id == waiting.id
    assert run!(waiting).state == :claimed
  end
end

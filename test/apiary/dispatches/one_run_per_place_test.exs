defmodule Apiary.Dispatches.OneRunPerPlaceTest do
  # One run at a time writes a place (`Apiary.Dispatches.claim/4`,
  # `Apiary.Dispatches.WritePlace.take/1`): a claim passes a waiting run with access `write`
  # whose place another run claimed or handed over holds, whatever its work item, leaves it
  # waiting, and takes the next run of the queue; once the other run ends, a claim takes
  # it. A run that reads takes no place. Two claims at once: `OneRunPerPlaceRacesTest`.
  # The order of runs of processes on one place: `Apiary.Stages.SharedRunTest`.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DeliveryFixtures, only: [seen_change_request_fixture: 2]

  import Apiary.DispatchedRunsFixtures,
    only: [handed_over: 4, walk_resolved!: 2, walked_claim: 2, workspace_gateway!: 1]

  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.{DispatchRun, WritePlace}
  alias Apiary.WorkItems.WorkItemTarget

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    _gateway = workspace_gateway!(scope)
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{scope: scope, key: key}
  end

  # A run of take in `take_in` of the work item, its walk resolved at `access`.
  defp queue!(work_item, take_in, access \\ :write) do
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, take_in) end)
    walk_resolved!(run, access_level: access)
    run
  end

  defp run!(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)

  # The run `active`, claimed or handed over as `state`, with its places.
  defp active!(ctx, active, state) do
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
    active
  end

  # A work item whose first take in has a run in `state`, and whose second take in has a
  # run of `access` waiting: `{active, waiting}`.
  defp busy!(ctx, state, access \\ :write) do
    work_item = work_item_fixture(ctx.scope)
    active = active!(ctx, queue!(work_item, 1), state)
    waiting = queue!(work_item, 2, access)
    assert %DispatchRun{state: :waiting, end_cause: nil} = run!(waiting)
    {active, waiting}
  end

  for state <- [:claimed, :handed_over] do
    test "a run waits while another run that writes its place is #{state}", ctx do
      {_active, waiting} = busy!(ctx, unquote(state))

      assert {:ok, :none} = walked_claim(ctx.key, Dispatches.now())
      assert %DispatchRun{state: :waiting, end_cause: nil} = run!(waiting)
    end
  end

  test "runs of one work item in two targets write two places, side by side", ctx do
    work_item = work_item_fixture(ctx.scope)
    [first, second] = for _n <- 1..2, do: destination_fixture(ctx.scope)

    {:ok, work_item} =
      WorkItemTarget.set(work_item, [{first, "The page."}, {second, "The API."}])

    active = queue!(work_item, 1)
    waiting = queue!(work_item, 2)

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^waiting.id),
        set: [target_id: second.id]
      )

    assert [%{collection: web} = web_place] = WritePlace.of_run(run!(active))
    assert [%{collection: api} = api_place] = WritePlace.of_run(run!(waiting))
    assert {web, api} == {first.collection_external_ref, second.collection_external_ref}

    # The work item's places are both, in the order of its targets.
    assert WritePlace.work_places(Repo.get!(Apiary.WorkItems.WorkItem, work_item.id)) ==
             [web_place, api_place]

    active!(ctx, active, :claimed)
    assert {:ok, %{run: %{id: id}}} = walked_claim(ctx.key, Dispatches.now())
    assert id == waiting.id
  end

  test "a run that reads takes no place and waits for none", ctx do
    {_active, waiting} = busy!(ctx, :handed_over, :read)
    assert WritePlace.of_run(waiting) == []

    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(ctx.key, Dispatches.now())
    assert id == waiting.id
  end

  test "runs of two work items that write one change request go one after another", ctx do
    change = seen_change_request_fixture(ctx.scope.organisation.id, write_path: "sale-price")
    place = %{collection: change.collection, path: "sale-price"}

    [first, second] =
      for _item <- 1..2 do
        run = ctx.scope |> work_item_fixture() |> queue!(1)

        {1, _rows} =
          Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
            set: [named_change_request_id: change.id]
          )

        run!(run)
      end

    assert place in WritePlace.of_run(first)
    assert place in WritePlace.of_run(second)

    assert {:ok, :ok} = Repo.transact(fn -> {:ok, WritePlace.take(first)} end)

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^first.id),
        set: [state: :handed_over]
      )

    assert {:ok, :busy} = Repo.transact(fn -> {:ok, WritePlace.take(second)} end)
    assert %DispatchRun{id: id} = WritePlace.holder(ctx.scope.organisation.id, [place], nil)
    assert id == first.id
  end

  test "a claim passes the waiting run of a held place and takes the next run", ctx do
    {_active, waiting} = busy!(ctx, :handed_over)
    next = ctx.scope |> work_item_fixture() |> queue!(1)
    assert DateTime.before?(waiting.queued_at, next.queued_at)

    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(ctx.key, Dispatches.now())
    assert id == next.id
    assert %DispatchRun{state: :waiting, end_cause: nil} = run!(waiting)
  end

  # The check after the place's lock: a run that holds the place, claimed by a claim that
  # committed after this claim's pick read the queue.
  test "the claim does not take a place whose other run was claimed since its pick", ctx do
    {active, waiting} = busy!(ctx, :claimed)
    assert {:ok, :busy} = Repo.transact(fn -> {:ok, WritePlace.take(waiting)} end)

    [place] = WritePlace.of_run(active)
    assert %DispatchRun{id: id} = WritePlace.holder(ctx.scope.organisation.id, [place], nil)
    assert id == active.id

    free = ctx.scope |> work_item_fixture() |> queue!(1)
    assert {:ok, :ok} = Repo.transact(fn -> {:ok, WritePlace.take(free)} end)
  end

  test "once the other run that writes its place ends, a claim takes the waiting run", ctx do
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

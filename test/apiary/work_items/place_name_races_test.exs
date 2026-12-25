defmodule Apiary.WorkItems.PlaceNameRacesTest do
  # Work items of one organisation taken in at the same time in two workspaces, whose
  # numbers and titles give one name. Each side runs on a separate connection, outside the
  # SQL sandbox, so each commits and each waits on the other's locks as it would in
  # production. Not async: what these tests commit is visible to every other test while
  # they run, and they delete it again before they end.
  #
  # The rule under test (`Apiary.WorkItems.PlaceName.next/3`): the names of one number in
  # an organisation are taken one at a time, so both take ins succeed, with two names.
  use ExUnit.Case, async: false

  import Apiary.OrganisationsFixtures, only: [workspace_fixture: 1, workspace_scope: 2]
  import Apiary.Races

  alias Apiary.{Repo, WorkItems}
  alias Apiary.WorkItems.{PlaceName, WorkItem}

  @moduletag needs: :factory

  @await 60_000

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    %{scope: scope, other: workspace_scope(scope.user, workspace_fixture(scope.organisation))}
  end

  defp take_in(scope, title), do: fn -> WorkItems.take_in_test(scope, title) end

  defp names(answers) do
    for {:ok, %WorkItem{} = work_item} <- answers, do: work_item.place_name
  end

  test "the second waits for the first, then has the next name", ctx do
    {first, first_pid} = hold(take_in(ctx.scope, "Keep the price"))
    assert {:ok, %WorkItem{number: 1, place_name: "1-keep-the-price"}} = first.result

    second = start(take_in(ctx.other, "Keep the price"))
    await_blocked(second.backend, first_pid)
    commit(first)

    assert {:ok, %WorkItem{number: 1, place_name: "1-keep-the-price-2"}} =
             Task.await(second.task, @await)
  end

  test "a title that spells the next name waits too, and both succeed", ctx do
    {first, first_pid} = hold(take_in(ctx.scope, "Keep the price 2"))
    second = start(take_in(ctx.other, "Keep the price"))
    await_blocked(second.backend, first_pid)
    commit(first)

    assert {:ok, %WorkItem{place_name: "1-keep-the-price"}} = Task.await(second.task, @await)
  end

  # Each take in closes the live test work item of its workspace first, so each holds a
  # work item and its runs when it takes the name's lock.
  test "both at once succeed, again and again", ctx do
    for number <- 1..3 do
      answers =
        together([take_in(ctx.scope, "Keep the price"), take_in(ctx.other, "Keep the price")])

      assert Enum.sort(names(answers)) == [
               "#{number}-keep-the-price",
               "#{number}-keep-the-price-2"
             ]
    end
  end

  test "another number does not wait", ctx do
    next = fn scope, number -> PlaceName.next(scope.workspace, number, "Keep the price") end
    {first, _first_pid} = hold(fn -> next.(ctx.scope, 1) end)

    second = start(fn -> Repo.transact(fn -> {:ok, next.(ctx.other, 2)} end) end)
    assert Task.await(second.task) == {:ok, "2-keep-the-price"}
    commit(first)
  end

  # On a connection outside the sandbox: there, a call outside a transaction is one.
  test "a name is refused outside a transaction", ctx do
    assert_raise ArgumentError, ~r/inside the transaction/, fn ->
      PlaceName.next(ctx.scope.workspace, 1, "Keep the price")
    end
  end
end

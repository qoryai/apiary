defmodule Apiary.WorkItems.MemberActionsRacesTest do
  # What a member gives Explore, racing the same action or a close of the same work
  # item. Each side runs on a separate connection, outside the SQL sandbox, so each
  # commits and each waits on the other's locks as it would in production. Not async:
  # what these tests commit is visible to every other test while they run, and they
  # delete it again before they end; the adapter, which outlives an organisation, by what
  # it made.
  #
  # The rule under test (`Apiary.WorkItems.Moves`): an answer, a confirmation and a run
  # asked again hold the work item `FOR UPDATE` before they read where Explore stands, so
  # a second side waits for the first, then reads what the first left: the run it named
  # no longer the latest, the take in confirmed, or the work item ended.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Apiary.MemberRunsFixtures, only: [with_member!: 2]
  import Apiary.Races
  import Apiary.StagesFixtures, only: [place_row!: 2, starts_fixture: 2]
  import Apiary.WorkItemsFixtures

  alias Apiary.{MemberSessions, Repo, Stages, WorkItems}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Adapters.Connection
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Artifacts.{Artifact, Version}
  alias Apiary.WorkItems.{Confirmation, Feedback, WorkItem, WorkItemEvent}
  alias ApiaryWeb.WorkItemLive.Decision
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag needs: :factory

  # Wide, so a slow machine fails no race by its clock: a side that never ends fails the
  # test only after this long.
  @await 60_000

  setup_all :clean_up_leftovers
  setup :setup_races

  setup do
    %{scope: scope} = sign_up()
    work_item = work_item_fixture(scope)

    # Registered after the setup of `Apiary.Races`, so it runs before that one: the
    # organisation and its rows first, then the adapter.
    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from o in Organisation, where: o.id == ^scope.organisation.id)
      Repo.delete_all(from c in Connection, where: c.adapter_id == ^work_item.adapter_id)
      Repo.delete_all(from k in AccessKey, where: k.node_id == ^work_item.adapter_id)
      Repo.delete_all(from n in Node, where: n.id == ^work_item.adapter_id)
      Sandbox.checkin(Repo)
    end)

    %{scope: scope, work_item: work_item}
  end

  defp answer(ctx),
    do: fn -> WorkItems.answer(ctx.scope, ctx.work_item, 1, %{"1" => "At checkout."}) end

  defp confirm(ctx), do: fn -> WorkItems.confirm(ctx.scope, ctx.work_item, 1) end
  defp explore_again(ctx), do: fn -> WorkItems.explore_again(ctx.scope, ctx.work_item, 1) end
  defp close(ctx), do: fn -> WorkItems.close(ctx.scope, ctx.work_item) end

  defp await(%{task: task}), do: Task.await(task, @await)

  defp asked!(ctx),
    do: explore_run_fixture(ctx.work_item, result: questions_result(["Which basket?"]))

  defp proposed!(ctx), do: explore_run_fixture(ctx.work_item, result: understood_result())

  defp count(schema, ctx),
    do: Repo.aggregate(from(r in schema, where: r.work_item_id == ^ctx.work_item.id), :count)

  # The versions of the work item's questions: the run's, and one for each answer kept.
  defp questions_versions(ctx),
    do:
      Repo.aggregate(
        from(v in Version,
          join: a in Artifact,
          on: a.id == v.artifact_id,
          where: a.work_item_id == ^ctx.work_item.id and a.type == "questions"
        ),
        :count
      )

  defp kinds(ctx),
    do:
      Repo.all(
        from e in WorkItemEvent,
          where: e.work_item_id == ^ctx.work_item.id,
          order_by: [asc: e.at, asc: e.id],
          select: e.kind
      )

  defp runs(ctx),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^ctx.work_item.id,
          order_by: r.attempt,
          select: {r.attempt, r.state}
      )

  # Two sides of `fun`: the first holds the work item, the second waits on it, then
  # answers once the first commits.
  defp twice(fun) do
    {first, first_pid} = hold(fun)
    second = start(fun)
    await_blocked(second.backend, first_pid)
    commit(first)
    {first.result, await(second)}
  end

  test "two answers to one run: the second waits, then finds the run no longer the latest", ctx do
    asked!(ctx)

    assert {{:ok, %WorkItem{}}, {:error, :stale}} = twice(answer(ctx))

    assert questions_versions(ctx) == 2
    assert kinds(ctx) == [:taken_in, :answered]
    assert runs(ctx) == [{1, :ended}, {2, :waiting}]
  end

  test "two sends of one comment: the second waits, then finds it sent", ctx do
    proposed!(ctx)
    stage = [expect_stage: ctx.work_item.stage_id]
    {:ok, _draft} = Feedback.add(ctx.scope, ctx.work_item, %{text: "Shorter, please."}, stage)

    assert {{:ok, %WorkItem{}}, {:error, :stale}} =
             twice(fn -> Feedback.send_all(ctx.scope, ctx.work_item, 1, %{}, stage) end)

    assert Feedback.list(ctx.scope, ctx.work_item) == []
    assert kinds(ctx) == [:taken_in, :answered]
    assert runs(ctx) == [{1, :ended}, {2, :waiting}]
  end

  @tag needs: :workflow_model
  test "two sends of one comment at a later gate: the second waits, then finds it sent", ctx do
    %{scope: scope} = ctx
    shape = "st_p9w5cvh311"

    # Its run leaves the work item at the gate, where the second could send too.
    starts_fixture(scope.workspace, [
      %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
    ])

    proposed!(ctx)
    :ok = place_row!(ctx.work_item.id, stage_id: shape, stage_state: :at_gate)
    work_item = Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
    stage = [expect_stage: shape]
    {:ok, _draft} = Feedback.add(scope, work_item, %{text: "Fewer screens."}, stage)

    assert {{:ok, %WorkItem{}}, {:error, :nothing_to_send}} =
             twice(fn -> Feedback.send_all(scope, work_item, 1, %{}, stage) end)

    assert Feedback.list(scope, work_item) == []
    assert runs(ctx) == [{1, :ended}, {2, :waiting}]
  end

  @tag needs: :workflow_model
  test "two decisions with one mark: the second waits, then finds the stage changed", ctx do
    %{scope: scope} = ctx
    proposed!(ctx)
    place = [stage_id: "st_p9w5cvh311", stage_state: :at_gate, stage_round: 0, stage_entry: 0]
    :ok = place_row!(ctx.work_item.id, place)
    work_item = with_member!(ctx.work_item, scope.user)
    %{seen: seen, acts: acts} = Decision.read(scope, work_item)
    %{id: act} = Enum.find(acts, &(&1.label == "Send"))
    asked = %{seen: seen, act: act, answers: [], comment: "Shorter."}

    decide = fn ->
      MemberSessions.decide(scope, work_item.public_id, &Decision.decide(&1, &2, &3, asked))
    end

    assert twice(decide) == {:ok, {:error, :changed}}
  end

  test "two runs asked again: the second waits, then finds the run no longer the latest", ctx do
    explore_run_fixture(ctx.work_item)

    assert {{:ok, %WorkItem{}}, {:error, :stale}} = twice(explore_again(ctx))

    assert kinds(ctx) == [:taken_in, :explore_again]
    assert runs(ctx) == [{1, :ended}, {2, :waiting}]
  end

  test "two confirmations of one proposal: the second waits, then finds it confirmed", ctx do
    proposed!(ctx)

    assert {{:ok, %WorkItem{}}, {:error, :not_waiting}} = twice(confirm(ctx))

    assert count(Confirmation, ctx) == 1
    assert kinds(ctx) == [:taken_in, :confirmed]
  end

  test "an answer beside a close: it waits, then finds the work item closed", ctx do
    asked!(ctx)

    {closed, closed_pid} = hold(close(ctx))
    assert {:ok, %WorkItem{state: :closed}} = closed.result
    answering = start(answer(ctx))
    await_blocked(answering.backend, closed_pid)
    commit(closed)

    assert {:error, :not_live} = await(answering)
    assert questions_versions(ctx) == 1
    assert kinds(ctx) == [:taken_in, :closed]
  end
end

defmodule Apiary.Runs.WorkedTest do
  # The workflow filter of the Runs list and its section of the Filter menu
  # (`Apiary.Runs.Worked`): the workflows a run ran, by its session records, else the one its
  # run of the queue starts with.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [run_fixture: 1]
  import Apiary.RunListFixtures

  alias Apiary.Runs
  alias Apiary.Runs.{Filters, SessionRecord}

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    both = run_fixture(scope)
    session!(both, queue_run!(scope, both, queued: [workflow: "write-reply"]), 1, "write-reply")
    session!(both, nil, 2, "check-reply")

    waiting = run_fixture(scope)
    queue_run!(scope, waiting, queued: [workflow: "check-reply"])

    # A run of no queue has no workflow.
    direct = run_fixture(scope)
    %{scope: scope, both: both, waiting: waiting, direct: direct}
  end

  defp session!(run, queued, number, workflow) do
    Repo.insert!(%SessionRecord{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      run_id: run.id,
      dispatch_run_id: queued && queued.id,
      session_number: number,
      workflow: workflow
    })
  end

  defp ids(scope, params) do
    all = Repo.all(from r in Runs.Run, select: r.id)
    Enum.sort(Runs.matching_ids(scope, Filters.parse(params, :runs), all))
  end

  test "keeps the runs that ran the workflow, and those that are to run it", ctx do
    assert ids(ctx.scope, %{"workflow" => "write-reply"}) == [ctx.both.id]

    assert ids(ctx.scope, %{"workflow" => "check-reply"}) ==
             Enum.sort([ctx.both.id, ctx.waiting.id])

    assert ids(ctx.scope, %{"workflow" => "other"}) == []
    assert length(ids(ctx.scope, %{})) == 3
  end

  test "is offered with each workflow's runs, and narrows by its name or its id", ctx do
    facet = fn opts -> Runs.run_facets(ctx.scope, Filters.parse(%{}, :runs), opts).workflow end

    assert facet.([]) == %{
             options: [{"check-reply", "check-reply", 2}, {"write-reply", "write-reply", 1}],
             total: 2
           }

    assert %{options: [{"write-reply", "write-reply", 1}], total: 1} =
             facet.(narrow: %{"workflow" => " WRITE"})
  end

  test "has a test work item's run under the built-in workflow, not its stage's", ctx do
    tested = run_fixture(ctx.scope)
    walk = %{state: :resolved, origin: :builtin, workflow: "hello"}
    queued = queue_run!(ctx.scope, tested, queued: [workflow: "check-reply"], walk: walk)

    check = fn ->
      assert ids(ctx.scope, %{"workflow" => "hello"}) == [tested.id]
      refute tested.id in ids(ctx.scope, %{"workflow" => "check-reply"})

      assert Runs.run_facets(ctx.scope, Filters.parse(%{}, :runs)).workflow.options == [
               {"check-reply", "check-reply", 2},
               {"hello", "hello", 1},
               {"write-reply", "write-reply", 1}
             ]
    end

    check.()
    session!(tested, queued, 1, "check-reply")
    check.()
  end

  test "leaves out the runs of another workspace" do
    %{scope: other} = sign_up_fixture()
    assert ids(other, %{"workflow" => "check-reply"}) == []

    assert Runs.run_facets(other, Filters.parse(%{}, :runs)).workflow ==
             %{options: [], total: 0}
  end
end

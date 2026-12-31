defmodule Apiary.Dispatches.VariablesWaitTest do
  # A run whose agent ended it with the verdict `escalate`, with a point that asks a person
  # to add variables to the run's target: its run of the queue ends, and the run that
  # continues it is queued at its place, waiting for the names its agent does not receive
  # (`Apiary.Dispatches.RunEnd`, `Apiary.Dispatches.requeue_for_variables/2`). A claim
  # takes it once a write of the variables gives the agent each name
  # (`Apiary.Dispatches.release_variables/1`). Its page reads as the run it continues
  # stopped (`Apiary.Runs.Waiting`).
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.{Projector, Run, Waiting}
  alias Apiary.Variables
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.{PreparationComponents}
  alias QoryUI.RichText

  @moduletag needs: [:factory, :secrets, :workflow_model]

  @names ["SITE_URL", "API_URL"]

  setup do
    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope)
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(scope, key)

    target =
      target_fixture(%{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        system: "github.example",
        path: "example/site",
        first_seen_at: DateTime.utc_now()
      })

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id),
        set: [target_id: target.id]
      )

    %{
      scope: scope,
      key: key,
      target: target,
      dispatch_run: Repo.get!(DispatchRun, dispatch_run.id),
      run: run
    }
  end

  # The run's verdict, `escalate` with one point that asks for `names`, its text of this
  # test alone: the store keeps one file for equal contents.
  defp asked!(%{dispatch_run: dispatch_run}, names) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))

    point = %{
      "text" => "The build needs the site's address #{System.unique_integer([:positive])}.",
      "action" => "run_again",
      "variables" => names
    }

    {:ok, _version} =
      Apiary.Stages.Artifacts.push_json(
        {:run, dispatch_run},
        work_item,
        "verdict",
        %{"verdict" => "escalate", "points" => [point]},
        stage_id: dispatch_run.stage_id
      )
  end

  # A run of a stage of a work item taken in, handed over in the target, as the stage
  # runner runs it.
  defp staged!(ctx) do
    work_item = Apiary.StagesFixtures.taken_in_fixture(ctx.scope)
    queued = Apiary.StagesFixtures.newest_run(work_item)
    %{dispatch_run: dispatch_run, run: run} = handed_over(ctx.scope, ctx.key, queued, %{})

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^dispatch_run.id),
        set: [target_id: ctx.target.id]
      )

    {%{ctx | dispatch_run: Repo.get!(DispatchRun, dispatch_run.id), run: run}, work_item}
  end

  defp set!(ctx, holder, name, attrs \\ %{}) do
    {:ok, variable} =
      Variables.create_variable(ctx.scope, holder, Map.merge(%{name: name, value: "x"}, attrs))

    variable
  end

  defp waits(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id).waits_for_variables

  # The run's exit, completed with exit 0, projected.
  defp exited!(%{run: run}) do
    event_fixture(run, 9, "run.exited", %{"state" => "succeeded", "exit_code" => 0})
    assert {:ok, %Run{exited_at: %DateTime{}}} = Projector.project(run)
  end

  defp runs_of(work_item_id) do
    Repo.all(
      from d in DispatchRun,
        where: d.work_item_id == ^work_item_id,
        order_by: d.attempt,
        select: {d.attempt, d.state, d.waits_for_variables}
    )
  end

  defp next!(%{dispatch_run: dispatch_run}),
    do:
      Repo.one!(
        from d in DispatchRun,
          where: d.work_item_id == ^dispatch_run.work_item_id and d.attempt == 2
      )

  test "queues the run that continues it, which waits until each name has a value", ctx do
    asked!(ctx, @names)
    exited!(ctx)

    assert %Run{state: "failed"} = Repo.get!(Run, ctx.run.id)

    assert runs_of(ctx.dispatch_run.work_item_id) == [
             {1, :ended, nil},
             {2, :waiting, @names}
           ]

    next = next!(ctx)
    paused_id = ctx.dispatch_run.id
    assert %DispatchRun{continues_id: ^paused_id} = next
    assert next.queued_at == ctx.dispatch_run.queued_at
    assert next.of == ctx.dispatch_run.of + 1

    # Its page and the lists read as the run it continues stopped.
    :ok = walks_resolved!()
    target = %{public_id: ctx.target.public_id, system: "github.example", path: "example/site"}
    assert Waiting.reason(next) == {:variables, target, @names}
    assert Waiting.starts_all([next.id]) == %{next.id => {:variables, target, @names}}

    assert next.id
           |> then(&Waiting.starts_all([&1])[&1])
           |> PreparationComponents.starts_words(nil)
           |> RichText.plain_text() ==
             "Add SITE_URL and API_URL to example/site's variables."

    # A workspace's value of one reaches the agent too: the page names the other alone.
    set!(ctx, :workspace, "API_URL")
    assert {:ok, :none} = walked_claim(ctx.key, Dispatches.now())
    assert Waiting.reason(next) == {:variables, target, ["SITE_URL"]}

    # An `AGENT_` value of the other, at any level: the wait ends, and a claim takes the
    # continuation.
    set!(ctx, :workspace, "AGENT_SITE_URL")
    assert waits(next) == nil
    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(ctx.key, Dispatches.now())
    assert id == next.id
  end

  test "asks for three names in one line", ctx do
    asked!(ctx, ["SITE_URL", "API_URL", "TOKEN_ISSUER"])
    exited!(ctx)

    assert next!(ctx).id
           |> then(&Waiting.starts_all([&1])[&1])
           |> PreparationComponents.starts_words(nil)
           |> RichText.plain_text() ==
             "Add SITE_URL, API_URL and TOKEN_ISSUER to example/site's variables."
  end

  test "a workspace's locked value reaches the agent, and an update of a target's variable " <>
         "lets the run go",
       ctx do
    # The workspace's locked value sets the target's aside, and reaches the agent.
    set!(ctx, ctx.target, "API_URL")
    set!(ctx, :workspace, "API_URL", %{locked: true})
    typo = set!(ctx, ctx.target, "SITE_UR")

    asked!(ctx, @names)
    exited!(ctx)
    next = next!(ctx)
    assert waits(next) == ["SITE_URL"]

    {:ok, _variable} = Variables.update_variable(ctx.scope, typo, %{name: "SITE_URL"})
    assert waits(next) == nil
  end

  test "a stage's run is continued at its stage, which keeps running with no escalation",
       ctx do
    {staged, work_item} = staged!(ctx)
    assert %WorkItem{stage_state: :running} = Apiary.Stages.at_row(work_item)

    asked!(staged, ["SITE_URL"])
    exited!(staged)

    next = Repo.one!(from d in DispatchRun, where: d.continues_id == ^staged.dispatch_run.id)

    assert %DispatchRun{state: :waiting, waits_for_variables: ["SITE_URL"]} = next
    assert next.stage_id == staged.dispatch_run.stage_id

    assert %WorkItem{stage_state: :running} =
             Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

    refute open_escalation?(work_item)
  end

  for state <- [:waiting, :ended] do
    test "a stage's run is continued while a run of another process is #{state}", ctx do
      {staged, work_item} = staged!(ctx)
      Apiary.StagesFixtures.conflict_run_fixture(staged.dispatch_run, unquote(state))
      asked!(staged, ["SITE_URL"])
      exited!(staged)

      next = Repo.one!(from d in DispatchRun, where: d.continues_id == ^staged.dispatch_run.id)
      assert %DispatchRun{state: :waiting, waits_for_variables: ["SITE_URL"], attempt: 3} = next
      refute open_escalation?(work_item)
    end
  end

  test "a deleted target's secret gives the agent back the workspace's variable it hid",
       ctx do
    set!(ctx, :workspace, "SITE_URL")
    set!(ctx, :workspace, "API_URL")

    # A secret of several values hides the variable and reaches no run's agent.
    {:ok, secret} =
      Apiary.Secrets.create_secret(
        ctx.scope,
        %{
          name: "API_URL",
          values: [%{value_id: "shop", value: "a"}, %{value_id: "docs", value: "b"}]
        },
        ctx.target
      )

    asked!(ctx, @names)
    exited!(ctx)
    next = next!(ctx)
    assert waits(next) == ["API_URL"]

    {:ok, _secret} = Apiary.Secrets.delete_secret(ctx.scope, secret)
    assert waits(next) == nil
  end

  test "a stored secret that reaches the agent ends the wait, with hosts or without", ctx do
    asked!(ctx, @names)
    exited!(ctx)
    next = next!(ctx)
    assert waits(next) == @names

    # A workspace's secret without hosts reaches the agent under its name.
    {:ok, _secret} =
      Apiary.Secrets.create_secret(ctx.scope, %{name: "SITE_URL", value: "https://example.com"})

    assert Variables.not_for_agent(ctx.scope.workspace, ctx.target, @names) == ["API_URL"]
    assert waits(next) == @names

    # A target's secret with hosts reaches it as a placeholder of its name.
    {:ok, _secret} =
      Apiary.Secrets.create_secret(
        ctx.scope,
        %{
          name: "API_URL",
          value: "fixture-api-token",
          package_source: %{hosts: ["api.example.com"], scheme: "bearer"}
        },
        ctx.target
      )

    assert waits(next) == nil

    # A claim takes it, with both secrets.
    assert {:ok, %{registered: run}} = walked_claim(ctx.key, Dispatches.now())
    assert run.dispatch_run_id == next.id
    assert length(Apiary.Runs.RunSecrets.rows(run)) == 2
  end

  test "a secret of several values does not end the wait", ctx do
    asked!(ctx, ["API_URL"])
    exited!(ctx)
    next = next!(ctx)

    {:ok, _secret} =
      Apiary.Secrets.create_secret(
        ctx.scope,
        %{
          name: "API_URL",
          values: [%{value_id: "shop", value: "a"}, %{value_id: "docs", value: "b"}]
        },
        ctx.target
      )

    assert Variables.not_for_agent(ctx.scope.workspace, ctx.target, ["API_URL"]) == ["API_URL"]
    assert waits(next) == ["API_URL"]
  end

  test "waits only for the names the agent does not receive when the run ended", ctx do
    set!(ctx, :workspace, "AGENT_API_URL")

    asked!(ctx, @names)
    exited!(ctx)

    assert [{1, :ended, nil}, {2, :waiting, ["SITE_URL"]}] =
             runs_of(ctx.dispatch_run.work_item_id)
  end

  test "a stage's run whose names all reach the agent is not continued: the stage escalates",
       ctx do
    {staged, work_item} = staged!(ctx)
    for name <- @names, do: set!(ctx, ctx.target, name)

    asked!(staged, @names)
    exited!(staged)

    refute Repo.exists?(from d in DispatchRun, where: d.continues_id == ^staged.dispatch_run.id)

    assert %WorkItem{stage_state: :escalated} =
             Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

    assert open_escalation?(work_item)
  end

  test "a run a member cancelled is not continued", ctx do
    asked!(ctx, @names)

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
        set: [cancel_requested_at: DateTime.utc_now()]
      )

    exited!(ctx)

    # It reads as its exit says, not as an escalated end, so nothing continues it.
    assert %Run{state: "completed", exit_state: "completed"} = Repo.get!(Run, ctx.run.id)
    assert runs_of(ctx.dispatch_run.work_item_id) == [{1, :ended, nil}]
  end

  defp open_escalation?(work_item),
    do:
      Repo.exists?(
        from e in Apiary.Stages.Escalation,
          where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
      )
end

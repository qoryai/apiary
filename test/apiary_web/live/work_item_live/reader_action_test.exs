defmodule ApiaryWeb.WorkItemLive.ReaderActionTest do
  @moduledoc """
  What each reader of a run that ended with an end code reads on the pages, by their role
  (`Apiary.Stages.StopCause.action/4`): the same cause for everyone, then the action the
  reader's role allows, on the work item's block "What Qory needs from you", and on the
  run page, under the cause of the failed step and in How it ended.
  """
  # Not async: an instance admin's grant acts on the instance's organisation, which every
  # test shares.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2, where: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [events_fixture: 2]
  import Apiary.StagesFixtures, only: [taken_in_fixture: 1, end_run!: 3]

  alias Apiary.Repo
  alias Apiary.Runs.{Projector, Run}

  @moduletag needs: :factory

  setup :register_and_log_in_user

  # The connection of `reader`: the scope's person, an owner; a member of the scope's
  # organisation; or a member made an instance admin.
  defp conn_of(:owner, %{conn: conn}), do: conn

  defp conn_of(:member, %{scope: scope}) do
    %{user: user} = member_fixture(scope)
    log_in_user(build_conn(), user)
  end

  defp conn_of(:instance_admin, %{scope: scope}) do
    %{user: user} = member_fixture(scope)
    {:ok, _grant} = Apiary.Organisations.grant_instance_admin(user)
    log_in_user(build_conn(), user)
  end

  # A work item at Explore whose run ended with `code`, its step `kind` failed: the work
  # item and the registered run.
  defp stopped!(scope, code, kind) do
    stopped_after!(scope, code, [
      {1, "run.step_started", %{"step" => 1, "name" => kind, "kind" => kind}},
      {2, "run.step_exited", %{"step" => 1, "state" => "failed", "exit_code" => 1}}
    ])
  end

  # The same, for a run with the step events `events`.
  defp stopped_after!(scope, code, events) do
    work_item =
      scope
      |> taken_in_fixture()
      |> end_run!(nil, %{
        state: "failed",
        exit_state: "failed",
        exit_reason: code,
        reason: code,
        outcome_state: "failed"
      })

    run = Repo.one!(Run |> where(dispatch_run_id: ^newest_run_id(work_item)))

    events_fixture(run, events)

    {:ok, projected} = Projector.project(run)

    # The projection of the steps keeps the run's end.
    projected =
      projected
      |> Ecto.Changeset.change(Map.take(run, [:state, :exit_state, :exit_reason, :reason]))
      |> Repo.update!()

    {work_item, projected}
  end

  defp newest_run_id(work_item) do
    Repo.one!(
      from(d in Apiary.Dispatches.DispatchRun,
        where: d.work_item_id == ^work_item.id,
        order_by: [desc: d.attempt],
        limit: 1,
        select: d.id
      )
    )
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # What `conn`'s reader reads: the work item's point, and the run page's cause of its
  # failed step and How it ended. Explore's tab shows the point while the stage waits.
  defp pages(conn, scope, work_item, run) do
    base = ~p"/#{scope.organisation}/#{scope.workspace}"
    {:ok, explore, _html} = live(conn, base <> "/work/#{work_item.number}/explore")
    {:ok, page, _html} = live(conn, base <> "/runs/#{run.number}")
    render_async(page)

    %{
      point: text(explore, "#work-item-needs-point-1"),
      run_page: page |> render() |> LazyHTML.from_fragment()
    }
  end

  defp run_page_text(document, selector),
    do:
      document
      |> LazyHTML.query(selector)
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")

  test "a refused push: the cause for everyone, then each reader's action", ctx do
    {work_item, run} = stopped!(ctx.scope, "push_refused", "push")
    t = work_item.target_path
    org = ctx.scope.organisation.name
    cause = "#{t} did not allow the push."

    for {reader, action} <- [
          member:
            "Ask an admin of #{org} to check that the integration for #{t} may push to branches whose names start with qory/.",
          owner:
            "Check that the integration for #{t} may push to branches whose names start with qory/, for example that no branch rule protects them.",
          instance_admin:
            "Ask an admin of #{org} to check that the integration for #{t} may push to branches whose names start with qory/."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      assert seen.point == cause <> " " <> action, "#{reader}"
      assert run_page_text(seen.run_page, "#run-why-action") == action, "#{reader}"
    end
  end

  test "a target that could not be fetched: the action after the failed step's cause too", ctx do
    {work_item, run} = stopped!(ctx.scope, "target_fetch_failed", "clone")
    t = work_item.target_path
    org = ctx.scope.organisation.name

    for {reader, action} <- [
          member:
            "Ask an admin of #{org} to check that the connection for #{t} still reaches it.",
          owner: "Check that the connection for #{t} still reaches it."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      assert seen.point == "The machine could not fetch #{t}. " <> action,
             "#{reader}"

      assert run_page_text(seen.run_page, "[id$='-cause']") =~ ~r/ #{Regex.escape(action)}\z/,
             "#{reader}"

      assert run_page_text(seen.run_page, "#run-why-action") == action, "#{reader}"
    end
  end

  test "a failed call to Qory Apiary: the line as it is, then each reader's action, on every page",
       ctx do
    {work_item, run} = stopped!(ctx.scope, "run_api_failed", "clone")
    ws = ctx.scope.workspace.name
    line = "Explore stopped: a call from qory to Qory Apiary failed."

    for {reader, action} <- [
          member:
            "If it fails again, ask an admin of #{ws} to see the cause on the page of run ##{run.number}.",
          owner: "If it fails again, see the cause on the page of run ##{run.number}."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      # Both lines, in that order, in the block on Explore's tab.
      assert seen.point == line <> " " <> action, "#{reader}"
      assert run_page_text(seen.run_page, "#run-why-action") == action, "#{reader}"
    end
  end

  test "a failed call to Qory Apiary whose point has a fix: the fix, then each reader's action",
       ctx do
    {work_item, run} = stopped!(ctx.scope, "run_api_failed", "clone")
    ws = ctx.scope.workspace.name

    escalation =
      Repo.one!(from(e in Apiary.Stages.Escalation, where: e.work_item_id == ^work_item.id))

    [point] = escalation.points

    escalation
    |> Ecto.Changeset.change(points: [Map.put(point, "fix", "Run Explore again.")])
    |> Repo.update!()

    for {reader, action} <- [
          member:
            "If it fails again, ask an admin of #{ws} to see the cause on the page of run ##{run.number}.",
          owner: "If it fails again, see the cause on the page of run ##{run.number}."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      assert seen.point =~ ~r/ Run Explore again\. #{Regex.escape(action)}\z/, "#{reader}"
    end
  end

  test "a runtime that could not be installed: the cause, then each reader's action, after the failed step's cause too",
       ctx do
    {work_item, run} = stopped!(ctx.scope, "runtime_install_failed", "compose")
    ws = ctx.scope.workspace.name
    cause = "The machine could not install the runtime."

    for {reader, action} <- [
          member:
            "If it fails again, ask an admin of #{ws} to see the cause on the page of run ##{run.number}.",
          owner: "If it fails again, see the cause on the page of run ##{run.number}."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      assert seen.point == cause <> " " <> action, "#{reader}"

      assert run_page_text(seen.run_page, "[id$='-cause']") ==
               "Compose failed with exit code 1. " <> action,
             "#{reader}"

      assert run_page_text(seen.run_page, "#run-why-action") == action, "#{reader}"
    end
  end

  # Forager stops the container step, so its exit is `cancelled`; then qory's step that
  # starts the session fails. The cause line is about the first.
  test "a step out of disk space: the cause, then each reader's action, after that step's cause too",
       ctx do
    {work_item, run} =
      stopped_after!(ctx.scope, "step_out_of_disk", [
        {1, "run.step_started",
         %{"step" => 1, "name" => "step first/check", "kind" => "container"}},
        {2, "run.step_exited",
         %{"step" => 1, "state" => "cancelled", "exit_code" => 143, "reason" => "out_of_disk"}},
        {3, "run.step_started", %{"step" => 2, "name" => "start session 1", "kind" => "host"}},
        {4, "run.step_exited", %{"step" => 2, "state" => "failed", "exit_code" => 1}}
      ])

    ws = ctx.scope.workspace.name

    for {reader, action} <- [
          member:
            "If it fails again, ask an admin of #{ws} to see the cause on the page of run ##{run.number}.",
          owner: "If it fails again, see the cause on the page of run ##{run.number}."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      assert seen.point == "A step ran out of disk space. " <> action, "#{reader}"

      assert run_page_text(seen.run_page, "[id$='-cause']") ==
               "Step first/check failed with exit code 143. " <> action,
             "#{reader}"

      assert run_page_text(seen.run_page, "#run-why-action") == action, "#{reader}"
    end
  end

  test "a machine not set up on the workspace's pool: the cause, then one action in place of its fix",
       ctx do
    {work_item, run} = stopped!(ctx.scope, "machine_setup_invalid", "clone")
    ws = ctx.scope.workspace.name
    cause = "The machine was not set up for this run."

    for {reader, action} <- [
          member: "Ask an admin of #{ws} to see the cause on the page of run ##{run.number}.",
          owner: "See the cause on the page of run ##{run.number}."
        ] do
      seen = pages(conn_of(reader, ctx), ctx.scope, work_item, run)

      assert seen.point == cause <> " " <> action, "#{reader}"
    end

    # The point that the stage's status builds for the owner: its action alone as the fix.
    assert %{escalation: %{points: [point]}} = Apiary.Stages.status(work_item, ctx.scope)
    assert point["fix"] == "See the cause on the page of run ##{run.number}."
  end

  test "an action for after another round leaves Run another round the filled button", ctx do
    {work_item, run} = stopped!(ctx.scope, "forge_unreachable", "clone")
    base = ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}"

    for reader <- [:member, :owner] do
      {:ok, view, _html} = live(conn_of(reader, ctx), base <> "/work/#{work_item.number}/explore")

      point = text(view, "#work-item-needs-point-1")
      assert point =~ ~r/If it fails again, .*the page of run ##{run.number}\.\z/, point
      assert filled(view) == ["work-item-stage-escalation-another"], "#{reader}"
    end
  end

  # The ids of the filled (primary) buttons of the stage card and of the block "What Qory
  # needs from you".
  defp filled(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#work-item-stage .btn-primary, #work-item-needs .btn-primary")
    |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
  end
end

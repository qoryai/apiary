defmodule ApiaryWeb.ProcessVersionPickTest do
  # The field Process version of the dialogs that start a run, while the workspace has a
  # trial process version: on a work item's page and at the Backlog's Take in, for a member
  # who may edit the process. The line of what starts follows the pick, and the run is of
  # the version picked.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @field ~s(select[name="process_version"])
  @dialog "#spend-dialog-form"
  @take_in "#take-in-dialog-form"

  setup :register_and_log_in_user

  # A trial whose first stage runs look-closer in place of explore-a-ticket.
  defp trial!(scope) do
    document =
      Map.update!(Processes.current(scope.workspace).document, "stages", fn [first | stages] ->
        [%{first | "sequence" => [%{"workflow" => "look-closer"}]} | stages]
      end)

    :ok = Processes.record_declared(scope.workspace, ["explore-a-ticket", "look-closer"])
    {:ok, trial} = Processes.save(scope, scope.workspace, document, trial: true)
    trial
  end

  # A work item whose Explore escalated.
  defp escalated!(scope) do
    scope
    |> taken_in_fixture()
    |> end_run!(fn run, _registered ->
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          %{
            "verdict" => "escalate",
            "points" => [%{"text" => "The ticket has no basket.", "action" => "run_again"}]
          },
          stage_id: run.stage_id
        )
    end)
  end

  defp page(scope, work_item),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"

  # The dialog of Run another round, opened.
  defp another_round(view) do
    view
    |> form("#work-item-stage-escalation-form", %{"note" => ""})
    |> render_submit(%{"how" => "another_round"})
  end

  defp pick(view, form, version),
    do: view |> form(form, %{"process_version" => version}) |> render_change()

  test "a work item's dialog has no field while the workspace has no trial", ctx do
    work_item = escalated!(ctx.scope)
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item))
    another_round(view)

    assert has_element?(view, @dialog)
    refute has_element?(view, @field)
  end

  test "a work item's dialog starts the run of the trial picked", ctx do
    trial = trial!(ctx.scope)
    work_item = escalated!(ctx.scope)
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item))
    another_round(view)

    assert has_element?(view, "#{@field} option[selected]", "Current")
    assert has_element?(view, "#{@field} option", "Trial #{trial.number}")
    assert has_element?(view, "#spend-dialog-line", "Starts Explore on ")

    pick(view, @dialog, "#{trial.number}")
    assert has_element?(view, "#{@field} option[selected]", "Trial #{trial.number}")
    assert has_element?(view, "#spend-dialog-line", "Starts Explore on ")

    view |> form(@dialog) |> render_submit()
    run = newest_run(work_item)
    assert {run.workflow, run.process_version_id} == {"look-closer", trial.id}
  end

  test "Confirm asks for a trial that starts a run, with no line for Current, which starts none",
       ctx do
    document =
      Map.update!(Processes.current(ctx.scope.workspace).document, "stages", fn [
                                                                                  explore,
                                                                                  next | r
                                                                                ] ->
        [explore, %{next | "sequence" => [%{"workflow" => "look-closer"}]} | r]
      end)

    :ok = Processes.record_declared(ctx.scope.workspace, ["explore-a-ticket", "look-closer"])
    {:ok, trial} = Processes.save(ctx.scope, ctx.scope.workspace, document, trial: true)
    work_item = explore_gate_fixture(ctx.scope)
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item))
    render_click(view, "confirm", %{"number" => "#{work_item.number}"})

    assert has_element?(view, "#{@field} option[selected]", "Current")
    refute has_element?(view, "#spend-dialog-line")

    pick(view, @dialog, "#{trial.number}")
    assert has_element?(view, "#spend-dialog-line", "Starts Shape on ")

    view |> form(@dialog) |> render_submit()
    run = newest_run(work_item)
    assert {run.workflow, run.process_version_id} == {"look-closer", trial.id}
  end

  test "a work item in a stage the process no longer has is moved to another stage", ctx do
    work_item = escalated!(ctx.scope)
    [explore | stages] = Processes.current(ctx.scope.workspace).document["stages"]
    stages = [%{explore | "id" => "st_aaaaaaaaaa", "name" => "Look"} | stages]
    document = %{Processes.current(ctx.scope.workspace).document | "stages" => stages}
    {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document)

    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item))
    html = render(view)
    assert html =~ "Its stage was removed. Move it to another stage."
    refute html =~ "The ticket has no basket."

    view
    |> form("#work-item-stage-move", %{"stage" => "st_aaaaaaaaaa", "note" => "Look again."})
    |> render_submit()

    if has_element?(view, @dialog), do: view |> form(@dialog) |> render_submit()

    assert %WorkItem{stage_id: "st_aaaaaaaaaa"} =
             Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

    assert newest_run(work_item).stage_id == "st_aaaaaaaaaa"
  end

  test "in a stage only a trial has, an owner acts in the trial and another member asks", ctx do
    current = Processes.current(ctx.scope.workspace).document
    :ok = Processes.record_declared(ctx.scope.workspace, ["explore-a-ticket"])

    document =
      Map.update!(current, "stages", fn [explore | stages] ->
        [%{explore | "id" => "st_aaaaaaaaaa", "name" => "Look"} | stages]
      end)

    {:ok, trial} = Processes.save(ctx.scope, ctx.scope.workspace, document, trial: true)
    ticket = backlog_ticket_fixture(ctx.scope)

    {:ok, taken} =
      Stages.in_version(trial, fn -> Apiary.WorkItems.take_in(ctx.scope, ticket.public_id) end)

    work_item = end_run!(Apiary.Stages.at_row(Repo.get!(WorkItem, taken.id)), understood_result())
    confirm = %{"number" => "#{work_item.number}"}

    {:ok, theirs, _html} =
      ctx.conn
      |> recycle()
      |> log_in_user(member_fixture(ctx.scope).user)
      |> live(page(ctx.scope, work_item))

    assert render_click(theirs, "confirm", confirm) =~
             "This stage is only in a trial. Ask an owner or an admin."

    assert Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).stage_id == "st_aaaaaaaaaa"

    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item))
    render_click(view, "confirm", confirm)
    refute has_element?(view, @dialog)
    assert Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).stage_id != "st_aaaaaaaaaa"
  end

  test "a trial dropped while its dialog is open starts nothing", ctx do
    trial = trial!(ctx.scope)
    work_item = escalated!(ctx.scope)
    before = newest_run(work_item)
    {:ok, view, _html} = live(ctx.conn, page(ctx.scope, work_item))
    another_round(view)
    pick(view, @dialog, "#{trial.number}")
    {:ok, _version} = Processes.drop_trial(ctx.scope, trial)

    view |> form(@dialog) |> render_submit()
    assert render(view) =~ "That version is no longer a trial."
    assert newest_run(work_item).id == before.id
  end

  test "a member who may not edit the process has no field, and a forged pick starts nothing",
       ctx do
    trial = trial!(ctx.scope)
    work_item = escalated!(ctx.scope)
    member = member_fixture(ctx.scope)

    {:ok, view, _html} =
      ctx.conn |> recycle() |> log_in_user(member.user) |> live(page(ctx.scope, work_item))

    another_round(view)
    refute has_element?(view, @field)

    render_submit(element(view, @dialog), %{"process_version" => "#{trial.number}"})
    assert newest_run(work_item).process_version_id != trial.id
  end

  test "the Backlog's Take in starts the run of the trial picked", ctx do
    trial = trial!(ctx.scope)
    ticket = backlog_ticket_fixture(ctx.scope, title: "Credit notes skip a number")

    {:ok, view, _html} =
      live(
        ctx.conn,
        ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/backlog?ticket=#{ticket.public_id}"
      )

    view |> element("#ticket-#{ticket.public_id}-take-in") |> render_click()
    assert has_element?(view, "#{@take_in} #{@field} option[selected]", "Current")

    pick(view, @take_in, "#{trial.number}")
    assert has_element?(view, "#{@take_in} #{@field} option[selected]", "Trial #{trial.number}")

    view |> form(@take_in) |> render_submit()
    work_item = Repo.get_by!(WorkItem, external_ref: ticket.external_ref)
    run = newest_run(work_item)
    assert {run.workflow, run.process_version_id} == {"look-closer", trial.id}
  end
end

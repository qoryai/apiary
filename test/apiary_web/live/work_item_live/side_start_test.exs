defmodule ApiaryWeb.WorkItemLive.SideStartTest do
  # A member's start of a process from the work item's More menu
  # (`ApiaryWeb.WorkItemComponents.work_item_header/1`, `Apiary.Stages.member_start/4`):
  # one item per process of the `qory.process/v2` file with a member start, by the
  # process's name, the spend dialog, the run it queues, the item while its start is open,
  # a start during another process's run, and where the menu has no item.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Facts.MemberStart
  alias Apiary.Stages.Session
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @conflicts %{
    "id" => "pr_5m2k8q4w7c",
    "name" => "Resolve conflicts",
    "start" => %{"event" => "change.conflicted"},
    "stages" => [
      %{
        "id" => "st_4c8w2m6q9k",
        "name" => "Resolve",
        "sequence" => [%{"workflow" => "resolve-conflicts"}],
        "gate" => %{"kind" => "none"}
      }
    ]
  }
  @update %{
    "id" => "pr_9q4w7c2m5k",
    "name" => "Update from base",
    "start" => %{"member" => true},
    "stages" => [
      %{
        "id" => "st_2k6q9m4c8w",
        "name" => "Update",
        "sequence" => [%{"workflow" => "update-from-base"}],
        "gate" => %{"kind" => "none"}
      }
    ]
  }

  setup :register_and_log_in_user

  # The work item at Shape's gate, in a v2 file whose processes are, in order: Deliver,
  # which it was taken in by; Update from base and Fix failed checks, each with a member
  # start; and Resolve conflicts, with none.
  setup %{scope: scope} do
    work_item = shape_gate_fixture(scope)
    v1 = Processes.current(scope.workspace).document
    %{"id" => fix} = fix_process_fixture(scope.workspace)
    version = Processes.current(scope.workspace)
    [deliver, fix_process] = version.document["processes"]
    processes = [deliver, @update, fix_process, @conflicts]

    version
    |> Ecto.Changeset.change(document: Map.put(version.document, "processes", processes))
    |> Repo.update!()

    %{work_item: work_item, fix: fix, update: @update["id"], v1: v1}
  end

  defp document!(scope, document) do
    scope.workspace
    |> Processes.current()
    |> Ecto.Changeset.change(document: document)
    |> Repo.update!()
  end

  defp open(conn, scope, work_item) do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}")

    view
  end

  defp item(id), do: "#work-item-head-start-#{id}"

  defp items(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#work-item-head-more [id^='work-item-head-start-']")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp hook(work_item, entry),
    do: %{
      "number" => Integer.to_string(work_item.number),
      "entry" => entry,
      "seen" => work_item.stage_id
    }

  test "one item per process with a member start, in the file's order, by the process's name",
       %{conn: conn, scope: scope, work_item: work_item} do
    view = open(conn, scope, work_item)

    assert items(view) == ["Run Update from base", "Run Fix failed checks"]
    assert has_element?(view, "#work-item-head-copy")
    assert has_element?(view, "#work-item-head-close")
  end

  test "a member starts a process: the dialog asks, and the confirm queues its run", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    fix: fix,
    update: update
  } do
    view = open(conn, scope, work_item)

    view |> element(item(fix)) |> render_click()
    assert has_element?(view, "#spend-dialog", "Run Fix failed checks?")
    view |> element("#spend-dialog-cancel") |> render_click()
    assert MemberStart.open_entries(work_item.id) == []
    assert newest_run(work_item).list_entry_id == nil

    view |> element(item(fix)) |> render_click()
    confirm_spend(view)
    run = newest_run(work_item)
    assert %{list_entry_id: ^fix, workflow: "fix-checks"} = run
    assert %WorkItem{stage_state: :at_gate} = reload(work_item)
    assert MemberStart.open_entries(work_item.id) == [fix]

    # While its run is queued, its item is off and reads Queued; a second start is refused.
    assert has_element?(view, "#{item(fix)}[disabled]", "Queued")
    refute has_element?(view, "#{item(update)}[disabled]")
    render_hook(view, "side_start", hook(work_item, fix))
    assert newest_run(work_item).id == run.id
  end

  test "during another process's run, the start asks nothing and queues a run of its process",
       %{conn: conn, scope: scope, work_item: work_item, fix: fix, update: update} do
    {:ok, _work_item} =
      Stages.member_start(scope, reload(work_item), fix, expect_stage: work_item.stage_id)

    fix_run = newest_run(work_item)
    view = open(conn, scope, work_item)

    view |> element(item(update)) |> render_click()
    refute has_element?(view, "#spend-dialog")
    assert %{list_entry_id: ^update} = newest_run(work_item)
    assert newest_run(work_item).id != fix_run.id
    assert Enum.sort(MemberStart.open_entries(work_item.id)) == Enum.sort([fix, update])

    # Each item reads the run of its process.
    assert has_element?(view, "#{item(fix)}[disabled]", "Queued")
    assert has_element?(view, "#{item(update)}[disabled]", "Queued")
  end

  test "a start that joins its process's run reads Starts next., then nothing while its " <>
         "session runs",
       %{conn: conn, scope: scope, work_item: work_item, fix: fix, update: update} do
    {:ok, run} = Repo.transact(fn -> Stages.queue_fact_run(reload(work_item), fix) end)
    run = run |> Ecto.Changeset.change(state: :handed_over) |> Repo.update!()

    # A newer run of another process, which the item does not read.
    {:ok, other} = Repo.transact(fn -> Stages.queue_fact_run(reload(work_item), update) end)

    # A session of the run, as the claim writes it.
    session = fn sequence ->
      Repo.insert!(%Session{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        dispatch_run_id: run.id,
        sequence: sequence,
        workflow: "fix-checks",
        source: :list,
        list_entry_id: fix
      })
    end

    session.(1)
    view = open(conn, scope, work_item)
    view |> element(item(fix)) |> render_click()
    refute has_element?(view, "#spend-dialog")
    assert newest_run(work_item).id == other.id
    assert has_element?(view, "#{item(fix)}[disabled]", "Starts next.")

    # The first session began before the click; the second, after it, runs the start.
    Repo.update_all(from(s in Session, where: s.dispatch_run_id == ^run.id),
      set: [forager_session: 1]
    )

    session.(2)
    view = open(conn, scope, work_item)
    assert has_element?(view, "#{item(fix)}[disabled]")
    refute has_element?(view, item(fix), "Starts next.")
    refute has_element?(view, item(fix), "Queued")
  end

  test "a reader who may not decide at the stage has no item, and a forged start is refused", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    fix: fix
  } do
    # The stage lists the scope's person alone as its approver.
    version = Processes.current(scope.workspace)
    path = ["processes", Access.at(0), "stages"]

    stages =
      for stage <- get_in(version.document, path) do
        if stage["id"] == work_item.stage_id,
          do: put_in(stage, ["gate", "approvers"], %{"members" => [scope.user.id]}),
          else: stage
      end

    document!(scope, put_in(version.document, path, stages))

    %{user: other} = member_fixture(scope)
    view = open(log_in_user(conn, other), scope, work_item)

    assert has_element?(view, "#work-item-head-copy")
    assert items(view) == []

    render_hook(view, "side_start", hook(work_item, fix))
    refute has_element?(view, "#spend-dialog")
    assert MemberStart.open_entries(work_item.id) == []
    assert newest_run(work_item).list_entry_id == nil
  end

  test "an ended work item, and one that waits for a person, have no item", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    fix: fix
  } do
    Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :waiting_answers)

    view = open(conn, scope, work_item)
    assert has_element?(view, "#work-item-head-copy")
    assert items(view) == []

    Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :at_gate)

    {:ok, _closed} = Apiary.WorkItems.close(scope, reload(work_item))
    view = open(conn, scope, work_item)
    refute has_element?(view, "#work-item-head-more")
    render_hook(view, "side_start", hook(work_item, fix))
    assert MemberStart.open_entries(work_item.id) == []
  end

  test "a work item in no stage has no item", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    fix: fix
  } do
    Apiary.StagesFixtures.place_row!(work_item.id, stage_id: nil, stage_state: nil)

    view = open(conn, scope, work_item)
    assert items(view) == []
    render_hook(view, "side_start", hook(work_item, fix))
    assert MemberStart.open_entries(work_item.id) == []
    assert newest_run(work_item).list_entry_id == nil
  end

  test "a v1 file has no item", %{conn: conn, scope: scope, work_item: work_item, v1: v1} do
    document!(scope, v1)

    view = open(conn, scope, work_item)
    assert has_element?(view, "#work-item-head-copy")
    assert items(view) == []
  end
end

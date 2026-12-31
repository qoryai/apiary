defmodule ApiaryWeb.WorkItemLive.StageNamesTest do
  # A process whose stages are Draft, Check and Send, in a workspace of the domain
  # "example": the work item's tabs and Thread, its row in the Work items list, the take in
  # dialog and the Runs list name its stages, and never the software process's.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.WorkItemProcess

  @moduletag needs: [:factory, :workflow_model]

  setup :register_and_log_in_user

  setup %{scope: scope} do
    scope = with_domain(scope, "example")
    _place = Apiary.DispatchedRunsFixtures.handover_place_fixture(scope)
    process!(scope, ["Draft", "Check", "Send"])
    %{scope: scope}
  end

  # The workspace's process saved with the stages `names`, each at a person's gate; the
  # first writes the proposal.
  defp process!(scope, names) do
    stages =
      for {name, i} <- Enum.with_index(names) do
        %{
          "id" => Enum.at(~w(st_d4k8mwq5z2 st_c7h2xn4c9p st_s9v3bt6r8f), i),
          "name" => name,
          "inputs" => [],
          "sequence" => [%{"workflow" => "step-#{i + 1}"}],
          "outputs" => if(i == 0, do: [%{"type" => "proposal", "required" => true}], else: []),
          "gate" => %{"kind" => "person", "approvers" => "members"}
        }
      end

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => stages
      })
  end

  defp at(scope, rest), do: "/#{scope.organisation.slug}/#{scope.workspace.slug}" <> rest

  # The words of the page at `path`, which never name a stage of the software process.
  defp words(conn, path) do
    {:ok, view, _html} = live(conn, path)
    words = view |> render() |> LazyHTML.from_document() |> LazyHTML.text() |> squeeze()
    refute words =~ ~r/\b(Explore|Shape|Build|Verify|Release)\b/
    words
  end

  defp squeeze(text), do: text |> String.split() |> Enum.join(" ")

  # The words of the work item's first stage's tab, of its Thread, and of the list.
  defp pages(conn, scope, work_item) do
    item = at(scope, "/work/#{work_item.number}")

    {words(conn, item <> "/explore"), words(conn, item <> "/thread"),
     words(conn, at(scope, "/work"))}
  end

  test "while the first stage waits, asks, proposes and is approved", %{conn: conn, scope: scope} do
    work_item = taken_in_fixture(scope)
    {tab, _thread, _list} = pages(conn, scope, work_item)
    assert tab =~ "Draft is queued."

    end_run!(work_item, questions_result(["Which price?"]))
    {tab, thread, list} = pages(conn, scope, work_item)
    assert tab =~ "Which price?"
    assert thread =~ "Draft"
    assert list =~ "Draft"

    work_item = explore_gate_fixture(scope)
    {tab, _thread, _list} = pages(conn, scope, work_item)
    assert tab =~ "Draft"

    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)
    {_tab, thread, _list} = pages(conn, scope, work_item)
    assert thread =~ "You approved the proposal. Ready for Check"
  end

  # The Thread's lines.
  defp thread(conn, scope, work_item) do
    {:ok, view, _html} = live(conn, at(scope, "/work/#{work_item.number}/thread"))

    for line <-
          LazyHTML.query(LazyHTML.from_fragment(render(view)), "[id^='work-item-thread-ev-']"),
        do: line |> LazyHTML.text() |> squeeze()
  end

  test "the Thread and the list name a stage that the process has no more", ctx do
    %{conn: conn, scope: scope} = ctx
    work_item = explore_gate_fixture(scope)
    gone = explore_gate_fixture(scope)
    {:ok, _work_item} = WorkItems.confirm(scope, gone, 1)

    # The process now starts at Sketch, and has neither Draft nor Check.
    document = Processes.current(scope.workspace).document
    [draft, _check, send] = document["stages"]
    sketch = %{draft | "id" => "st_aaaaaaaaaa", "name" => "Sketch"}

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{document | "stages" => [sketch, send]})

    lines = thread(conn, scope, work_item)
    assert Enum.any?(lines, &(&1 =~ "Draft started in"))
    refute Enum.any?(lines, &(&1 =~ "Sketch started"))

    # Under its group the row has the state alone; the group has the stage's name.
    row = "#work-item-#{gone.public_id}"
    {:ok, view, _html} = live(conn, at(scope, "/work"))
    assert has_element?(view, row, "Waits for a person")
    refute has_element?(view, row, "Ready for")

    {:ok, view, _html} = live(conn, at(scope, "/work?stage=shape"))
    assert has_element?(view, row, "Check · Waits for a person")
    refute has_element?(view, row, "Ready for")
  end

  test "a row at a removed stage does not wait for a person while a run is there", %{
    conn: conn,
    scope: scope
  } do
    [running, queued] =
      for _i <- 1..2 do
        work_item = explore_gate_fixture(scope)
        {:ok, work_item} = WorkItems.confirm(scope, work_item, 1)
        work_item
      end

    live_stage_run!(running)
    # A claimed run, which a save does not end, reads as queued until it is handed over.
    queued |> newest_run() |> Ecto.Changeset.change(state: :claimed) |> Repo.update!()

    document = Processes.current(scope.workspace).document
    [draft, _check, send] = document["stages"]

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{document | "stages" => [draft, send]})

    {:ok, view, _html} = live(conn, at(scope, "/work?stage=shape"))

    for {work_item, state} <- [{running, "Running"}, {queued, "Queued"}] do
      row = "#work-item-#{work_item.public_id}"
      assert has_element?(view, row, "Check · #{state}")
      refute has_element?(view, row, "Waits for a person")

      {:ok, page, _html} = live(conn, at(scope, "/work/#{work_item.number}"))
      assert has_element?(page, "#work-item-head-meta", "Check · #{state}")
    end
  end

  test "a row at a later stage reads Queued until its run is handed over", ctx do
    %{conn: conn, scope: scope} = ctx
    work_item = explore_gate_fixture(scope)
    {:ok, work_item} = WorkItems.confirm(scope, work_item, 1)
    assert %{state: :waiting} = newest_run(work_item)
    row = "#work-item-#{work_item.public_id}"

    # The board's columns and counts, and the groups with theirs.
    board = fn view ->
      for part <- [".q-wl-st-name", ".q-wl-st-n", ".q-wl-grp h2", ".q-band-n"],
          do:
            view
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query(part)
            |> Enum.map(&LazyHTML.text/1)
    end

    {:ok, view, _html} = live(conn, at(scope, "/work"))
    queued = board.(view)
    assert has_element?(view, row, "Queued")
    refute has_element?(view, row, "Running")

    {:ok, view, _html} = live(conn, at(scope, "/work?stage=shape"))
    assert has_element?(view, row, "Check · Queued")

    # The queued runs of another process, its first and a later round, are none of the
    # stage's.
    run = live_stage_run!(work_item)
    fix = fix_process_fixture(scope.workspace)
    ids = Map.take(run, [:organisation_id, :workspace_id, :work_item_id])

    process =
      WorkItemProcess
      |> struct(ids)
      |> struct(process_id: fix["id"], stage_id: "st_7h2xn4c9pd", stage_state: :running)
      |> struct(stage_round: 2)
      |> Repo.insert!()

    for {place, n} <- [
          {%{list_entry_id: fix["id"]}, 1},
          {%{work_item_process_id: process.id, round: 2}, 2}
        ] do
      DispatchRun
      |> struct(ids)
      |> struct(Map.take(run, [:target_id, :step, :take_in]))
      |> struct(attempt: run.attempt + n, of: run.of + n, run_id: Ecto.UUID.generate())
      |> struct(stage_id: "st_7h2xn4c9pd", queued_at: DateTime.utc_now())
      |> struct(place)
      |> Repo.insert!()

      {:ok, view, _html} = live(conn, at(scope, "/work?stage=shape"))
      assert has_element?(view, row, "Check · Running")
      assert has_element?(view, "#{row} .q-sdot-running")

      {:ok, view, _html} = live(conn, at(scope, "/work/#{work_item.number}"))
      assert has_element?(view, "#work-item-head-meta", "Check · Running")
      assert has_element?(view, "#work-item-head-meta ~ p", "Fix failed checks · Queued")
    end

    {:ok, view, _html} = live(conn, at(scope, "/work"))
    assert board.(view) == queued
  end

  test "the Thread names a run at a stage of another process", %{conn: conn, scope: scope} do
    work_item = explore_gate_fixture(scope)
    fix_process_fixture(scope.workspace)

    work_item
    |> newest_run()
    |> Ecto.Changeset.change(stage_id: "st_7h2xn4c9pd")
    |> Repo.update!()

    lines = thread(conn, scope, work_item)
    assert Enum.any?(lines, &(&1 =~ "Fix started in"))
    refute Enum.any?(lines, &(&1 =~ "Draft started"))
  end

  test "a failed run of the first stage", %{conn: conn, scope: scope} do
    work_item = taken_in_fixture(scope)
    end_run!(work_item, nil, %{state: "failed", exit_state: "failed", outcome_state: "failed"})

    {tab, thread, _list} = pages(conn, scope, work_item)
    assert tab =~ "Your decision on Draft"
    assert thread =~ "Draft"
  end

  test "an approval at the only stage names no next one", %{conn: conn, scope: scope} do
    process!(scope, ["Draft"])
    work_item = explore_gate_fixture(scope)
    {:ok, _work_item} = WorkItems.confirm(scope, work_item, 1)

    thread = words(conn, at(scope, "/work/#{work_item.number}/thread"))
    assert thread =~ "You approved the proposal"
    refute thread =~ "Ready for"
  end

  test "the take in dialog names the stage it starts", %{conn: conn, scope: scope} do
    ticket = backlog_ticket_fixture(scope)
    {:ok, view, _html} = live(conn, at(scope, "/backlog?ticket=#{ticket.public_id}"))
    view |> element("#backlog-ticket-take-in-button") |> render_click()

    dialog = view |> element("#take-in-dialog") |> render() |> LazyHTML.from_fragment()
    assert dialog |> LazyHTML.text() |> squeeze() =~ "starts Draft on"
  end
end

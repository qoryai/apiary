defmodule ApiaryWeb.WorkItemLive.OutsideCommentTest do
  # A comment from outside on a work item's change request in its Thread
  # (`ApiaryWeb.WorkItemLive.Comments.outside_line/1`): the comment and its count, Run
  # another round with the line of what it does (`Apiary.Stages.comment_offer/1`), the line
  # once a member acted (`Apiary.Facts.Comments.went/2`), the two states where the act
  # waits, and the act refused to a reader who may not decide at the stage.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
  @conflicts %{
    "id" => "conflicts",
    "workflow" => "resolve-conflicts",
    "when" => %{"event" => "change.conflicted"}
  }

  setup :register_and_log_in_user

  setup %{scope: scope} do
    work_item = shape_gate_fixture(scope)
    change_request = change_request_fixture(work_item)
    %{work_item: work_item, change_request: change_request}
  end

  # The processes of `entries`, besides the taken-in one.
  defp starts!(scope, entries), do: starts_fixture(scope.workspace, entries)

  # A comment from outside on `change_request`, as the work item's adapter reports it.
  defp comment!(work_item, change_request, text \\ "Show the order total beside each date.") do
    Repo.insert!(%Fact{
      organisation_id: change_request.organisation_id,
      workspace_id: change_request.workspace_id,
      change_request_id: change_request.id,
      work_item_id: work_item.id,
      adapter_id: work_item.adapter_id,
      kind: "change.review_commented",
      key: "c1",
      state: :open,
      summary: "Riley Example commented on the change.",
      reported_at: DateTime.utc_now(),
      comment_author_name: "Riley Example",
      comment_text: text,
      comment_url: "https://example.com/pull/7#comment-1"
    })
  end

  # A run of the process `id` alone, with its number.
  defp run!(work_item, id) do
    {:ok, run} = Repo.transact(fn -> Stages.queue_fact_run(reload(work_item), id) end)
    {run, number(run)}
  end

  defp number(run),
    do: Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: max(r.number))

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp integration(work_item), do: Apiary.Adapters.title(Repo.get!(Node, work_item.adapter_id))

  defp open(conn, scope, work_item) do
    path = ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/thread"
    {:ok, view, _html} = live(conn, path)
    view
  end

  defp box(fact), do: "#work-item-thread-oc-#{fact.id}"

  defp line(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  # Run another round, confirmed in its spend dialog where it opens one.
  defp click(view, fact) do
    view |> element("#{box(fact)}-round") |> render_click()
    confirm_spend(view)
  end

  test "the comment shows in the Thread with its link out, and counts beside the tab", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)
    name = integration(work_item)

    # The integration's tile, its first letter, comes before its name.
    letter = String.first(name)

    assert line(view, "#{box(fact)} .q-wi-box-h") =~
             "Riley Example commented on #{letter}#{name}"

    assert has_element?(view, "#{box(fact)} .q-bl-tile[aria-label='#{name}']")

    assert has_element?(
             view,
             "#{box(fact)}-out[href='https://example.com/pull/7#comment-1']",
             "Open on #{name}"
           )

    assert line(view, "#{box(fact)}-body") == "Show the order total beside each date."
    assert render(view) =~ ~r/Thread\s*<span[^>]*>\s*1\s*</
    assert Apiary.WorkItems.count_comments(scope, work_item) == 1
  end

  test "a member's act starts the feedback process's run, and the line names it", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage, @conflicts])
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") ==
             "The next triage-review run reads this comment."

    click(view, fact)
    run = newest_run(work_item)
    assert run.list_entry_id == start_id("triage")
    assert Repo.reload!(fact).acted_dispatch_run_id == run.id
    refute has_element?(view, "#{box(fact)}-round")

    assert line(view, "#{box(fact)}-line") ==
             "You clicked Run Shape again. triage-review reads this comment in " <>
               "Run #{number(run)}."

    assert has_element?(
             view,
             "#{box(fact)}-line a[href='/#{scope.organisation.slug}/#{scope.workspace.slug}/runs/#{number(run)}']"
           )
  end

  test "the act asks first in the spend dialog, and acts only once confirmed", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage, @conflicts])
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)

    view |> element("#{box(fact)}-round") |> render_click()
    assert has_element?(view, "#spend-dialog", "Run Shape again?")
    view |> element("#spend-dialog-cancel") |> render_click()
    refute has_element?(view, "#spend-dialog")
    assert %{acted_at: nil} = Repo.reload!(fact)
    assert has_element?(view, "#{box(fact)}-round")

    view |> element("#{box(fact)}-round") |> render_click()
    confirm_spend(view)
    assert %{acted_at: %DateTime{}} = Repo.reload!(fact)
    assert newest_run(work_item).list_entry_id == start_id("triage")
  end

  test "a click from a page that shows a stage the work item has left opens no dialog and acts not",
       %{conn: conn, scope: scope, work_item: work_item, change_request: change_request} do
    starts!(scope, [@triage, @conflicts])
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)

    view |> element("#{box(fact)}-round") |> render_click(%{"seen" => "an-earlier-stage"})
    refute has_element?(view, "#spend-dialog")
    assert %{acted_at: nil} = Repo.reload!(fact)
  end

  test "after the work item moves on, the line names the stage of the click", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage, @conflicts])
    fact = comment!(work_item, change_request)
    click(open(conn, scope, work_item), fact)
    run = newest_run(work_item)

    document = Processes.version_for(reload(work_item)).document
    %{"id" => build} = Enum.find(Processes.stages(document), &(&1["name"] == "Build"))
    row = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id

    {1, _rows} =
      Repo.update_all(from(p in Apiary.WorkItems.WorkItemProcess, where: p.id == ^row),
        set: [stage_id: build]
      )

    assert line(open(conn, scope, work_item), "#{box(fact)}-line") ==
             "You clicked Run Shape again. triage-review reads this comment in " <>
               "Run #{number(run)}."
  end

  test "during a run that reads notes, the act asks nothing and the run reads it next",
       %{conn: conn, scope: scope, work_item: work_item, change_request: change_request} do
    starts!(scope, [@triage, @conflicts])
    {_run, _number} = run!(work_item, start_id("triage"))
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)
    view |> element("#{box(fact)}-round") |> render_click()
    refute has_element?(view, "#spend-dialog")
    assert %{acted_at: %DateTime{}} = Repo.reload!(fact)
  end

  test "during a run that reads notes, the line says the run reads it after its current session",
       %{conn: conn, scope: scope, work_item: work_item, change_request: change_request} do
    starts!(scope, [@triage, @conflicts])
    {run, number} = run!(work_item, start_id("triage"))
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)
    click(view, fact)
    assert newest_run(work_item).id == run.id
    assert Repo.reload!(fact).acted_dispatch_run_id == run.id

    assert line(view, "#{box(fact)}-line") ==
             "You clicked Run Shape again. triage-review reads this comment in " <>
               "Run #{number} after its current session."
  end

  test "with no feedback process, the act works like Request changes", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@conflicts])
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") ==
             "Nothing runs for this comment until a member clicks Run Shape again. " <>
               "That works like Request changes, with this comment as the note."

    click(view, fact)
    # Request changes here queues no run, so the comment keeps none.
    assert %{acted_at: %DateTime{}, acted_dispatch_run_id: nil} = Repo.reload!(fact)

    assert line(view, "#{box(fact)}-line") ==
             "You clicked Run Shape again. This comment went to the work item like a " <>
               "Request changes note."
  end

  test "like Request changes: after the work item moves on, the line names the stage of the click",
       %{conn: conn, scope: scope, work_item: work_item, change_request: change_request} do
    starts!(scope, [@conflicts])
    fact = comment!(work_item, change_request)
    click(open(conn, scope, work_item), fact)
    assert %{acted_dispatch_run_id: nil} = Repo.reload!(fact)

    document = Processes.version_for(reload(work_item)).document
    %{"id" => build} = Enum.find(Processes.stages(document), &(&1["name"] == "Build"))
    row = Repo.get!(WorkItem, work_item.id).taken_in_work_item_process_id

    {1, _rows} =
      Repo.update_all(from(p in Apiary.WorkItems.WorkItemProcess, where: p.id == ^row),
        set: [stage_id: build]
      )

    assert line(open(conn, scope, work_item), "#{box(fact)}-line") ==
             "You clicked Run Shape again. This comment went to the work item like a " <>
               "Request changes note."
  end

  test "while a run that reads no note goes on, the act is off until it ends", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@conflicts])
    {_run, number} = run!(work_item, start_id("conflicts"))
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") ==
             "You can run Shape again when Run #{number} ends."

    assert has_element?(view, "#{box(fact)}-round[disabled]")
    render_hook(view, "comment_round", hook(work_item, fact))
    assert Repo.reload!(fact).acted_at == nil
  end

  test "while the stage runs and no session reads the comment, the line names the next run", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage])
    fact = comment!(work_item, change_request)
    place_row!(work_item.id, stage_state: :running)
    assert Stages.comment_offer(reload(work_item)) == {:error, :not_waiting}
    view = open(conn, scope, work_item)
    assert line(view, "#{box(fact)}-line") == "The next triage-review run reads this comment."
    refute has_element?(view, "#{box(fact)}-round")
    render_hook(view, "comment_round", hook(work_item, fact))
    assert Repo.reload!(fact).acted_at == nil

    # A closed work item offers nothing.
    {:ok, _closed} = Apiary.WorkItems.close(scope, reload(work_item))
    refute has_element?(open(conn, scope, work_item), "#{box(fact)}-line")
  end

  test "while the stage waits for answers, the act is off", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage])
    fact = comment!(work_item, change_request)

    Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :waiting_answers)

    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") ==
             "You can run Shape again when the questions are answered."

    assert has_element?(view, "#{box(fact)}-round[disabled]")
  end

  test "a reader who may not decide at the stage sees no act, and a forged one is refused", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage])
    fact = comment!(work_item, change_request)

    # The stage lists the scope's person alone as its approver.
    version = Processes.version_for(work_item)

    document =
      update_stage(
        version.document,
        work_item.stage_id,
        &put_in(&1, ["gate", "approvers"], %{"members" => [scope.user.id]})
      )

    version |> Ecto.Changeset.change(document: document) |> Repo.update!()

    %{user: other} = member_fixture(scope)
    view = open(log_in_user(conn, other), scope, work_item)

    assert has_element?(view, box(fact))
    refute has_element?(view, "#{box(fact)}-act")

    render_hook(view, "comment_round", hook(work_item, fact))
    assert Repo.reload!(fact).acted_at == nil
    assert newest_run(work_item).list_entry_id == nil
  end

  test "another member's act names them to the reader", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage])
    fact = comment!(work_item, change_request)
    %{user: other} = member_fixture(scope)
    theirs = workspace_scope(other, scope.workspace)

    assert {:ok, _work_item} =
             Apiary.WorkItems.round_on_comment(theirs, reload(work_item), fact.id,
               expect_stage: work_item.stage_id
             )

    view = open(conn, scope, work_item)
    name = Apiary.Accounts.User.short_name(other.email)

    assert line(view, "#{box(fact)}-line") ==
             "#{name} clicked Run Shape again. triage-review reads this comment in " <>
               "Run #{number(newest_run(work_item))}."
  end

  test "a blank comment, and one on an ended change request, offer no act", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@triage])
    blank = comment!(work_item, change_request, "  ")

    ended = change_request_fixture(work_item, state: :accepted, ended_at: DateTime.utc_now())
    gone = Repo.update!(Ecto.Changeset.change(comment!(work_item, ended), key: "c2"))

    view = open(conn, scope, work_item)
    assert has_element?(view, box(blank))
    assert has_element?(view, box(gone))
    refute has_element?(view, "#{box(blank)}-act")
    refute has_element?(view, "#{box(gone)}-act")
  end

  test "the comment's text is shown as text", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    fact = comment!(work_item, change_request, "<script>alert(1)</script> Round it.")
    view = open(conn, scope, work_item)
    html = render(view)
    refute html =~ "<script>alert(1)</script>"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt; Round it."
    assert line(view, "#{box(fact)}-body") == "<script>alert(1)</script> Round it."
  end

  test "a run queued after an act that queued none does not count as the act's", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    starts!(scope, [@conflicts])
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)
    click(view, fact)

    # The stage leaves the act's run, if any, behind; a run of a process comes later.
    end_runs!(work_item)

    Apiary.StagesFixtures.place_row!(work_item.id, stage_state: :at_gate)

    {later, _number} = run!(work_item, start_id("conflicts"))
    assert later.list_entry_id == start_id("conflicts")

    assert line(open(conn, scope, work_item), "#{box(fact)}-line") ==
             "You clicked Run Shape again. This comment went to the work item like a " <>
               "Request changes note."
  end

  test "the line names a workflow by the name its stack gives it", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    change_request: change_request
  } do
    alias Apiary.{Harnesses.Qory, PublicGitServer, QoryHarnessFixture}

    stack =
      String.replace(
        QoryHarnessFixture.files()["stacks/software/qory-stack.yaml"],
        "  explore-a-ticket: {name: Analyze request, access: read}\n",
        "  explore-a-ticket: {name: Analyze request, access: read}\n" <>
          "  triage-review: {access: write, name: \"Triage the review\"}\n"
      )

    repository =
      QoryHarnessFixture.serve!(
        Map.put(QoryHarnessFixture.files(), "stacks/software/qory-stack.yaml", stack)
      )

    newer = PublicGitServer.commit!(repository.dir, %{"NOTES.md" => "named"})
    assert Qory.read(newer) == {:ok, newer}
    pin_harness!(work_item, newer)
    # The names are read at the commit of the workspace's harness choice.
    {:ok, _stack} = Apiary.Stacks.Sources.choose(scope, {:qory, {:commit, newer}})

    assert Stages.workflow_name(Stages.workflow_names(scope.workspace), "triage-review") ==
             "Triage the review"

    starts!(scope, [@triage])
    fact = comment!(work_item, change_request)
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") ==
             "The next triage-review run reads this comment."

    click(view, fact)

    assert line(view, "#{box(fact)}-line") ==
             "You clicked Run Shape again. Triage the review reads this comment in " <>
               "Run #{number(newest_run(work_item))}."
  end

  # The work item's process version composes the Qory harness at `commit`.
  defp pin_harness!(work_item, commit) do
    version = Processes.version_for(work_item)

    template =
      Map.merge(version.template || %{}, %{
        "source" => "qory",
        "git" => Apiary.Harnesses.Qory.git(),
        "commit" => commit
      })

    version |> Ecto.Changeset.change(template: template) |> Repo.update!()
  end

  defp hook(work_item, fact),
    do: %{
      "number" => Integer.to_string(work_item.number),
      "fact" => fact.id,
      "seen" => work_item.stage_id
    }
end

defmodule ApiaryWeb.WorkItemLive.LinkedCommentTest do
  # A comment from outside on a change request linked to a work item, in its Thread
  # (`ApiaryWeb.WorkItemLive.Comments.outside_line/1`): the head that names the change
  # request, Start a run on it and its spend dialog (`Apiary.Stages.named_round/4`), the
  # reason in its place where Qory can't change the change request, the lines after the
  # click, and Take in once the run ended wanting changes.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures, only: [seen_change_request_fixture: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Processes, Repo, Stages, WorkItems}
  alias Apiary.ChangeRequests.Link
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @build "st_6ns22c4pav"
  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}

  setup :register_and_log_in_user

  setup %{scope: scope} do
    connection = ticket_connection_fixture(scope)

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
        set: [
          targets: true,
          change_kinds: ["pull-request"],
          change_nouns: %{
            "pull-request" => %{"one" => "pull request", "other" => "pull requests"}
          }
        ]
      )

    source_collection_fixture(scope, connection, %{
      external_ref: "R_shop",
      title: "acme/shop",
      target_collection_external_ref: "R_shop",
      target_system: "forge.example.com",
      target_path: "acme/shop"
    })

    process!(scope)
    version = starts_fixture(scope.workspace, [@triage])

    work_item = work_item!(scope, connection)

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: connection.adapter_id,
        collection: "R_shop",
        external_ref: "#44",
        write_path: "fix-total",
        change_kind: "pull-request"
      )

    link!(row, work_item)
    %{connection: connection, version: version, work_item: work_item, row: row}
  end

  # One stage, Build.
  defp process!(scope) do
    stage = %{
      "id" => @build,
      "name" => "Build",
      "inputs" => [],
      "sequence" => [%{"workflow" => "plan-the-build"}],
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }

    {:ok, version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [stage]
      })

    version
  end

  defp work_item!(scope, connection) do
    work_item =
      work_item_fixture(scope,
        connection_id: connection.id,
        target_collection_external_ref: "R_shop",
        external_ref: "acme/shop##{System.unique_integer([:positive])}"
      )

    Apiary.StagesFixtures.place_row!(work_item.id, stage_id: @build, stage_state: :at_gate)

    reload(work_item)
  end

  defp link!(row, work_item) do
    Repo.insert!(%Link{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      change_request_id: row.id,
      evidence: :member
    })
  end

  defp comment!(row, text \\ "Round the tax too.") do
    Repo.insert!(%Fact{
      organisation_id: row.organisation_id,
      change_request_id: row.id,
      adapter_id: row.adapter_id,
      kind: "change.review_commented",
      key: "c#{System.unique_integer([:positive])}",
      state: :open,
      summary: "Riley Example commented on the change.",
      reported_at: DateTime.utc_now(),
      comment_author_name: "Riley Example",
      comment_text: text,
      comment_url: "https://example.com/pull/44#comment-1"
    })
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp number(run),
    do: Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: max(r.number))

  defp set!(work_item, fields), do: Apiary.StagesFixtures.update_work_item!(work_item.id, fields)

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

  defp run_link(scope, number),
    do: "a[href='/#{scope.organisation.slug}/#{scope.workspace.slug}/runs/#{number}']"

  defp start!(scope, work_item, fact),
    do: WorkItems.named_round(scope, reload(work_item), fact.id, expect_stage: @build)

  test "the comment names its change request, counts, and offers Start a run with no line", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)} .q-wi-box-h") =~
             ~r/^Riley Example commented on acme\/shop ?#44/

    assert has_element?(view, "#{box(fact)}-start", "Start a run on #44")
    refute has_element?(view, "#{box(fact)}-line")
    assert WorkItems.count_comments(scope, work_item) == 1
    assert newest_run(work_item) == nil
  end

  test "Start a run asks in the spend dialog, then starts one run that names the change request",
       %{conn: conn, scope: scope, work_item: work_item, row: row} do
    fact = comment!(row)
    view = open(conn, scope, work_item)

    view |> element("#{box(fact)}-start") |> render_click()
    assert has_element?(view, "#spend-dialog", "Start a run on #44?")
    view |> element("#spend-dialog-cancel") |> render_click()
    assert %Fact{acted_at: nil} = Repo.reload!(fact)

    view |> element("#{box(fact)}-start") |> render_click()
    confirm_spend(view)
    run = newest_run(work_item)
    assert run.named_change_request_id == row.id
    refute has_element?(view, "#{box(fact)}-start")
    assert line(view, "#{box(fact)}-line") =~ ~r/^You started Run #{number(run)} ?just now\.$/
    assert has_element?(view, "#{box(fact)}-line #{run_link(scope, number(run))}")
  end

  test "while a run goes on, the click waits for it, and the line names that run", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    {:ok, going} = Repo.transact(fn -> Stages.queue_fact_run(work_item, start_id("triage")) end)
    view = open(conn, scope, work_item)

    view |> element("#{box(fact)}-start") |> render_click()
    confirm_spend(view)
    assert newest_run(work_item).id == going.id

    assert line(view, "#{box(fact)}-line") =~
             ~r/^You asked for a run ?just now\. It starts when Run #{number(going)} ends\.$/

    assert has_element?(view, "#{box(fact)}-line #{run_link(scope, number(going))}")
  end

  test "a start that joins the run of its process that names the change request names that run",
       %{conn: conn, scope: scope, connection: connection, row: row} do
    build = %{
      "id" => @build,
      "name" => "Build",
      "inputs" => [],
      "sequence" => [%{"workflow" => "plan-the-build"}],
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }

    analyze = %{
      "id" => "st_zr4p98sye1",
      "name" => "Analyze feedback",
      "inputs" => [],
      "sequence" => [%{"workflow" => "triage-review"}],
      "outputs" => [],
      "gate" => %{"kind" => "none"}
    }

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v2",
        "machine" => "default",
        "processes" => [
          %{
            "id" => "pr_7whv0xsbsg",
            "name" => "Deliver",
            "start" => %{"take_in" => true},
            "stages" => [build]
          },
          %{
            "id" => "pr_sh3kxwa7kb",
            "name" => "Analyze feedback",
            "start" => %{"feedback" => "new"},
            "stages" => [analyze]
          }
        ]
      })

    work_item = work_item!(scope, connection)
    link!(row, work_item)
    first = comment!(row)
    second = comment!(row, "Keep the old price.")
    assert {:ok, _work_item} = start!(scope, work_item, first)
    going = newest_run(work_item)
    assert going.named_change_request_id == row.id
    assert {:ok, _work_item} = start!(scope, work_item, second)
    assert newest_run(work_item).id == going.id

    view = open(conn, scope, work_item)

    assert line(view, "#{box(second)}-line") =~
             ~r/^You asked for a run ?just now\. It joins Run #{number(going)}\.$/

    assert has_element?(view, "#{box(second)}-line #{run_link(scope, number(going))}")
  end

  test "on another work item's page, a start that waits says no more than the ask", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    other = work_item!(scope, Repo.get!(Apiary.Adapters.Connection, work_item.connection_id))
    link!(row, other)
    {:ok, _going} = Repo.transact(fn -> Stages.queue_fact_run(work_item, start_id("triage")) end)
    assert {:ok, _work_item} = start!(scope, work_item, fact)

    assert line(open(conn, scope, other), "#{box(fact)}-line") =~
             ~r/^You asked for a run ?just now\.$/
  end

  test "a start that waits while the stage waits for a person names the stage", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    {:ok, _going} = Repo.transact(fn -> Stages.queue_fact_run(work_item, start_id("triage")) end)
    assert {:ok, _work_item} = start!(scope, work_item, fact)
    end_runs!(work_item)
    set!(work_item, stage_state: :escalated, stage_entry: 0)

    assert line(open(conn, scope, work_item), "#{box(fact)}-line") =~
             ~r/^You asked for a run ?just now\. It starts once Deliver is answered\.$/
  end

  test "with questions waiting, the line says so; with an escalation open, nothing shows", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    set!(work_item, stage_state: :waiting_answers)
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") ==
             "You can run Build again when the questions are answered."

    refute has_element?(view, "#{box(fact)}-start")

    set!(work_item, stage_state: :escalated, stage_entry: 0)
    view = open(conn, scope, work_item)
    refute has_element?(view, "#{box(fact)}-act")
  end

  test "a change request Qory can't change says so in place of the button, and refuses a forged click",
       %{conn: conn, scope: scope, work_item: work_item, row: row} do
    fact = comment!(row)
    row |> Ecto.Changeset.change(write_path: "qory/7-total") |> Repo.update!()
    view = open(conn, scope, work_item)

    assert line(view, "#{box(fact)}-line") == "Qory can't change this pull request."
    refute has_element?(view, "#{box(fact)}-start")

    render_hook(view, "named_round", %{
      "number" => work_item.number,
      "fact" => fact.id,
      "seen" => @build
    })

    assert %Fact{acted_at: nil} = Repo.reload!(fact)
  end

  test "a link that a member removed takes the comment out, but on the work item it ran for",
       %{conn: conn, scope: scope, work_item: work_item, row: row} do
    fact = comment!(row)
    assert {:ok, _work_item} = start!(scope, work_item, fact)

    other = work_item!(scope, Repo.get!(Apiary.Adapters.Connection, work_item.connection_id))

    link!(row, other)
    assert has_element?(open(conn, scope, other), box(fact))

    Repo.update_all(from(l in Link, where: l.change_request_id == ^row.id),
      set: [removed_at: DateTime.utc_now()]
    )

    refute has_element?(open(conn, scope, other), box(fact))
    assert WorkItems.count_comments(scope, other) == 0
    assert has_element?(open(conn, scope, work_item), box(fact))
    assert WorkItems.count_comments(scope, work_item) == 1
  end

  test "on a change request linked to two work items, the other's box names the click", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    connection = Repo.get!(Apiary.Adapters.Connection, work_item.connection_id)
    other = work_item!(scope, connection)
    link!(row, other)
    assert {:ok, _work_item} = start!(scope, work_item, fact)
    run = newest_run(work_item)
    view = open(conn, scope, other)

    refute has_element?(view, "#{box(fact)}-start")
    assert line(view, "#{box(fact)}-line") =~ ~r/^You started Run #{number(run)} ?just now\.$/
  end

  test "a reader who may not decide at the stage sees no act, and a forged one is refused", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row,
    version: version
  } do
    fact = comment!(row)

    document =
      update_stage(
        version.document,
        @build,
        &put_in(&1, ["gate", "approvers"], %{"members" => [scope.user.id]})
      )

    version |> Ecto.Changeset.change(document: document) |> Repo.update!()

    %{user: other} = member_fixture(scope)
    view = open(log_in_user(conn, other), scope, work_item)
    assert has_element?(view, box(fact))
    refute has_element?(view, "#{box(fact)}-act")

    render_hook(view, "named_round", %{
      "number" => work_item.number,
      "fact" => fact.id,
      "seen" => @build
    })

    assert %Fact{acted_at: nil} = Repo.reload!(fact)
  end

  test "once the run ended wanting changes, the box offers Take in", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    assert {:ok, _work_item} = start!(scope, work_item, fact)
    run = newest_run(work_item)

    version =
      stage_version!(work_item, "verdict", [
        json_file("verdict", %{"verdict" => "changes-requested"})
      ])

    Repo.insert!(%Apiary.Stages.Session{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      dispatch_run_id: run.id,
      sequence: 1,
      forager_session: 1,
      workflow: "triage-review",
      state: "succeeded",
      source: :list,
      list_entry_id: start_id("triage"),
      verdict_number: version.number
    })

    view = open(conn, scope, work_item)
    refute has_element?(view, "#{box(fact)}-take-in")
    end_runs!(work_item)

    assert has_element?(
             open(conn, scope, work_item),
             "#{box(fact)}-take-in[href='/#{scope.organisation.slug}/#{scope.workspace.slug}/change-requests/#{row.public_id}/take-in']",
             "Take in #44"
           )

    # On another work item the change request is linked to, the run is that one's.
    other = work_item!(scope, Repo.get!(Apiary.Adapters.Connection, work_item.connection_id))
    link!(row, other)
    view = open(conn, scope, other)
    assert line(view, "#{box(fact)}-line") =~ ~r/^You started Run #{number(run)} ?just now\.$/
    refute has_element?(view, "#{box(fact)}-take-in")
  end

  test "the page of a work item builds its Thread in as many reads for one comment as for many",
       %{conn: conn, scope: scope, work_item: work_item, row: row} do
    reads = fn ->
      ref = make_ref()
      parent = self()

      :telemetry.attach(
        "linked-comment-reads-#{inspect(ref)}",
        [:apiary, :repo, :query],
        # A read of this test or of the page it opens: the handler runs in the reading
        # process, and the page's has the test among its callers.
        fn _event, _measurements, _metadata, _config ->
          if parent in [self() | Process.get(:"$callers", [])], do: send(parent, {:read, ref})
        end,
        nil
      )

      _view = open(conn, scope, work_item)
      :telemetry.detach("linked-comment-reads-#{inspect(ref)}")
      count(ref, 0)
    end

    comment!(row)
    # The first open marks the gate (`Apiary.Stages.mark_gate/2`), so later opens read the
    # changes since; and it decodes the harness, unless another test did, which later opens
    # read from `Apiary.Harnesses.Qory.Memo`. Count from the second open.
    _view = open(conn, scope, work_item)
    one = reads.()
    for _n <- 1..5, do: comment!(row)
    assert reads.() == one
  end

  defp count(ref, n) do
    receive do
      {:read, ^ref} -> count(ref, n + 1)
    after
      0 -> n
    end
  end

  test "a change request that a run of another work item opened shows no act, and refuses a click",
       %{conn: conn, scope: scope, work_item: work_item, row: row} do
    other = work_item!(scope, Repo.get!(Apiary.Adapters.Connection, work_item.connection_id))

    {1, _rows} =
      Repo.update_all(from(c in Apiary.ChangeRequests.ChangeRequest, where: c.id == ^row.id),
        set: [origin: :run, work_item_id: other.id, workspace_id: other.workspace_id]
      )

    fact = comment!(row)
    view = open(conn, scope, work_item)
    assert has_element?(view, box(fact))
    refute has_element?(view, "#{box(fact)}-act")
    assert start!(scope, work_item, fact) == {:error, :other_work_item}
  end

  test "a run of another workspace is named with no link", %{
    conn: conn,
    scope: scope,
    work_item: work_item,
    row: row
  } do
    fact = comment!(row)
    other = work_item!(scope, Repo.get!(Apiary.Adapters.Connection, work_item.connection_id))
    assert {:ok, _work_item} = start!(scope, work_item, fact)
    run = newest_run(work_item)

    {:ok, there} =
      Apiary.Organisations.create_workspace(scope, %{
        "name" => "Elsewhere",
        "domain" => "software"
      })

    set!(other, workspace_id: there.id)
    link!(row, reload(other))

    {:ok, there_scope} =
      Apiary.Organisations.resolve_scope(
        Apiary.Accounts.Scope.for_user(scope.user),
        scope.organisation.slug,
        there.slug
      )

    view = open(conn, there_scope, reload(other))
    assert line(view, "#{box(fact)}-line") =~ ~r/^You started Run #{number(run)} ?just now\.$/
    refute has_element?(view, "#{box(fact)}-line a")
  end
end

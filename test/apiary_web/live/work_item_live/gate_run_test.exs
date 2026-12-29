defmodule ApiaryWeb.WorkItemLive.GateRunTest.NoRunRead do
  # A reader who may not read runs.
  def check(_scope, :"run.read", _subject), do: {:error, :forbidden}
  def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
end

defmodule ApiaryWeb.WorkItemLive.GateRunTest do
  # The gate card of a work item while a run goes on (`Apiary.Stages.gate_hold/1`), what
  # Request changes starts where a process reads the note, and the block of what
  # runs changed since the reader last saw the gate asking, else since a person last
  # approved a stage (`ApiaryWeb.WorkItemLive.GateChanges.since/3`).
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [push_output!: 3, questions_result: 1]

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Dispatches.{DispatchRun, WritePlace}
  alias Apiary.Runs.Run
  alias Apiary.Stages.{GateDecision, Session}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkItemLive.Decision

  @moduletag needs: [:factory, :workflow_model]

  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
  @conflicts %{
    "id" => "conflicts",
    "workflow" => "resolve-conflicts",
    "when" => %{"event" => "change.conflicted"}
  }
  @checks %{
    "id" => "checks",
    "workflow" => "fix-checks",
    "when" => %{"event" => "change.checks_failed"}
  }
  @approve "#work-item-stage-gate-approve-go"
  @hold "#work-item-stage-gate-hold"
  @since "#work-item-look-since"

  setup :register_and_log_in_user

  setup %{scope: scope} do
    work_item = shape_gate_fixture(scope)
    change_request_fixture(work_item)
    %{work_item: work_item}
  end

  # The processes of `entries`, besides the taken-in one.
  defp starts!(scope, entries), do: starts_fixture(scope.workspace, entries)

  # Makes `run` a run of `workspace` that holds the draft of `work_item`, with no target, as
  # a target is of one workspace.
  defp holds_from!(run, workspace, work_item) do
    record = Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.id)
    record = from r in Run, where: r.id == ^record
    Repo.update_all(record, set: [dispatch_run_id: nil])
    queued = from r in DispatchRun, where: r.id == ^run.id
    moved = [workspace_id: workspace.id, target_id: nil, state: :claimed]
    Repo.update_all(queued, set: moved)
    Repo.update_all(record, set: [dispatch_run_id: run.id, workspace_id: workspace.id])

    Repo.insert_all(
      WritePlace,
      for place <- WritePlace.work_places(work_item) do
        Map.merge(place, %{organisation_id: run.organisation_id, dispatch_run_id: run.id})
      end
    )
  end

  # A run of the process `id` alone, with its number.
  defp run!(work_item, id) do
    {:ok, run} = Repo.transact(fn -> Stages.queue_fact_run(reload(work_item), id) end)
    {run, Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.number)}
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp page(scope, work_item),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"

  defp open(conn, scope, work_item) do
    {:ok, view, _html} = live(conn, page(scope, work_item))
    view
  end

  defp line(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp run_link(%{organisation: organisation, workspace: workspace}, number),
    do: ~s|#{@hold} a.text-accent[href="#{~p"/#{organisation}/#{workspace}/runs/#{number}"}"]|

  defp requests(work_item) do
    Repo.all(
      from d in GateDecision,
        where: d.work_item_id == ^work_item.id and d.kind == :request_changes
    )
  end

  describe "while a run goes on" do
    test "Approve is off, and Send gives the run the comments", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@triage, @conflicts])
      {_run, number} = run!(work_item, start_id("triage"))
      view = open(conn, scope, work_item)

      assert line(view, @hold) ==
               "You can approve when Run #{number} ends. If you send comments now, " <>
                 "triage-review reads them in that run."

      assert has_element?(view, run_link(scope, number), "#{number}")

      assert has_element?(view, "#{@approve}[disabled]")
      assert has_element?(view, "#work-item-feedback-stage textarea")

      # A click sent all the same is refused.
      render_hook(view, "stage_approve", %{"seen" => work_item.stage_id, "note" => ""})
      assert %WorkItem{stage_id: stage_id, stage_state: :at_gate} = reload(work_item)
      assert stage_id == work_item.stage_id

      # The comment starts no run, so no dialog opens.
      send_feedback(view, %{"comment" => "Round the total up."})
      refute has_element?(view, "#spend-dialog")
      assert [_one] = requests(work_item)
      assert has_element?(view, @hold)
      assert has_element?(view, "#{@approve}[aria-describedby='work-item-stage-gate-hold']")

      # The run's end turns Approve on again, on the page as it is open.
      Repo.delete_all(GateDecision |> from(where: [kind: :request_changes]))
      end_run!(reload(work_item), nil)
      refute has_element?(view, @hold)
      refute has_element?(view, "#{@approve}[disabled]")
    end

    test "both are off where the run reads no comments", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@conflicts])
      {_run, number} = run!(work_item, start_id("conflicts"))
      view = open(conn, scope, work_item)

      assert line(view, @hold) ==
               "You can approve or send comments when Run #{number} ends."

      assert has_element?(view, run_link(scope, number), "#{number}")

      assert has_element?(view, "#{@approve}[disabled]")

      # What a person wrote before waits: Send is off, and no output has a comment button.
      view
      |> element("#work-item-feedback-stage")
      |> render_change(%{"comment" => "Round the total up."})

      assert has_element?(view, "#work-item-feedback-send[disabled]", "Send 1 comment")
      render_click(view, "send", %{"seen" => work_item.stage_id})
      assert requests(work_item) == []
    end

    test "the run's number is text for a reader who may not read runs", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@conflicts])
      {_run, number} = run!(work_item, start_id("conflicts"))
      :ok = Apiary.Edition.put_test_stub(__MODULE__.NoRunRead)
      view = open(conn, scope, work_item)

      assert line(view, @hold) == "You can approve or send comments when Run #{number} ends."
      refute has_element?(view, "#{@hold} a")
    end

    # Another workspace has another run with the same number.
    test "the number of a run of another workspace is text", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@conflicts])
      {run, number} = run!(work_item, start_id("conflicts"))
      holds_from!(run, workspace_fixture(scope.organisation), reload(work_item))
      view = open(conn, scope, work_item)

      assert line(view, @hold) == "You can approve or send comments when Run #{number} ends."
      refute has_element?(view, "#{@hold} a")
    end

    test "the line names the workflow by the name the workspace gives it", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@triage, @conflicts])

      :ok =
        Apiary.Processes.record_declared(scope.workspace, %{
          "triage-review" => %{access: :read, name: "Analyze feedback"}
        })

      {_run, number} = run!(work_item, start_id("triage"))
      view = open(conn, scope, work_item)

      assert line(view, @hold) ==
               "You can approve when Run #{number} ends. If you send comments now, " <>
                 "Analyze feedback reads them in that run."
    end
  end

  test "Send with no run going on says that it runs the process", %{
    conn: conn,
    scope: scope,
    work_item: work_item
  } do
    starts!(scope, [@triage])
    {_run, _number} = run!(work_item, start_id("triage"))
    end_run!(reload(work_item), nil)
    view = open(conn, scope, work_item)
    refute has_element?(view, @hold)
    send_feedback(view, %{"comment" => "Round the total up."})
    assert line(view, "#spend-dialog-title") == "Send 1 comment?"
    assert line(view, "#spend-dialog-line") == "Runs triage-review."
    view |> form("#spend-dialog-form") |> render_submit()
    assert [_one] = requests(work_item)
    assert %WorkItem{stage_state: :at_gate} = reload(work_item)
    assert newest_run(work_item).list_entry_id == start_id("triage")
  end

  describe "what runs changed since the reader last looked" do
    # A version of `pull-request` that `run` makes, after a session of its process.
    defp changed!(work_item, run, opts) do
      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "end_of_run"},
        "json_schema" => %{"type" => "object"}
      }

      template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
      id = Processes.version_for(reload(work_item)).id

      Repo.update_all(from(v in Processes.Version, where: v.id == ^id),
        set: [template: template]
      )

      entry = Keyword.get(opts, :entry, run.list_entry_id)

      Repo.insert!(%Session{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        dispatch_run_id: run.id,
        sequence: if(entry, do: 1, else: 0),
        forager_session: if(entry, do: 1, else: 0),
        workflow: run.workflow,
        base: "merged",
        source: :list,
        list_entry_id: run.list_entry_id,
        inserted_at: DateTime.utc_now()
      })

      artifact =
        Repo.get_by(Apiary.Artifacts.Artifact, work_item_id: work_item.id, type: "pull-request") ||
          artifact_fixture(work_item, "pull-request", "main")

      number = Repo.aggregate(Ecto.assoc(artifact, :versions), :count) + 1

      version_fixture(artifact, number,
        writer: :run,
        run_id: run.id,
        stage_id: run.stage_id,
        inserted_at: DateTime.utc_now()
      )
    end

    # A run of the process `id` that changes the work and ends.
    defp changes!(work_item, id, opts \\ []) do
      {run, number} = run!(work_item, id)
      version = if Keyword.get(opts, :version, true), do: changed!(work_item, run, opts)
      end_run!(reload(work_item), nil)
      {number, version}
    end

    test "is on the gate card with its sentence, for a reader who looked and approved, and since the approval for one who never looked",
         %{conn: conn, scope: scope, work_item: work_item} do
      starts!(scope, [@triage, @conflicts, @checks])

      # Nothing changed: no block.
      changes!(work_item, start_id("conflicts"), version: false)
      refute has_element?(open(conn, scope, work_item), @since)

      {conflict, version} = changes!(work_item, start_id("conflicts"))
      {checks, _version} = changes!(work_item, start_id("checks"))
      {merge, _version} = changes!(work_item, start_id("conflicts"), entry: nil)
      view = open(conn, scope, work_item)
      assert line(view, "#{@since} h2") == "Changed since you last looked"

      assert line(view, "#{@since}-runs-run-#{conflict}") ==
               "What changed: Run #{conflict} merged the base and resolved a conflict."

      assert line(view, "#{@since}-runs-run-#{checks}") ==
               "What changed: Run #{checks} fixed the failing checks."

      assert line(view, "#{@since}-runs-run-#{merge}") ==
               "What changed: Run #{merge} merged the base."

      assert has_element?(
               view,
               "#{@since}-runs-run-#{conflict} a[href*='#{version.public_id}']",
               "What changed"
             )

      assert line(view, "#{@since}-runs-yours") ==
               "Your approval of Explore stays on record for the work before the change."

      assert line(view, "#{@since}-runs-approve") == "Approve also covers the change."

      member = member_fixture(scope).user
      view = open(log_in_user(build_conn(), member), scope, work_item)
      assert line(view, "#{@since} h2") == "Changed since Explore was last approved"
      refute has_element?(view, "#{@since}-runs-yours")
      assert line(view, "#{@since}-runs-approve") == "Approve also covers the change."
    end

    test "is since the reader last saw the gate asking, through a refresh, and gone once they look again",
         %{scope: scope, work_item: work_item} do
      starts!(scope, [@conflicts])
      member = log_in_user(build_conn(), member_fixture(scope).user)
      refute has_element?(open(member, scope, work_item), @since)

      {number, _version} = changes!(work_item, start_id("conflicts"))
      view = open(member, scope, work_item)
      assert line(view, "#{@since} h2") == "Changed since you last looked"
      assert has_element?(view, "#{@since}-runs-run-#{number}")
      refute has_element?(view, "#{@since}-runs-yours")

      send(view.pid, {:work_items_changed, [work_item.public_id]})
      assert has_element?(view, "#{@since}-runs-run-#{number}")

      refute has_element?(open(member, scope, work_item), @since)
    end

    test "is in the decision that a program reads, which is no look, and is no part of its mark",
         %{conn: conn, scope: scope, work_item: work_item} do
      starts!(scope, [@conflicts])

      said = fn decision ->
        for %{kind: :changed_since, text: text} <- decision.notices, do: text
      end

      assert said.(Decision.read(scope, reload(work_item))) == []
      {number, _version} = changes!(work_item, start_id("conflicts"))
      decision = Decision.read(scope, reload(work_item))

      assert said.(decision) == [
               "What changed: Run #{number} merged the base and resolved a conflict.",
               "Your approval of Explore stays on record for the work before the change.",
               "Approve also covers the change."
             ]

      assert Decision.read(scope, reload(work_item)) == decision

      # The page still has it; the person then saw it, and the decision stays the same.
      assert has_element?(open(conn, scope, work_item), "#{@since}-runs-run-#{number}")
      looked = Decision.read(scope, reload(work_item))
      assert said.(looked) == []
      assert looked.seen == decision.seen

      asked = %{seen: decision.seen, act: "close", answers: [], comment: nil}
      hold = fn _before, act -> with {:ok, _done} <- act.(reload(work_item)), do: :ok end
      assert Decision.decide(scope, reload(work_item), hold, asked) == :ok
      assert reload(work_item).state == :closed
    end

    test "is there too while questions wait whose recommended options approve the stage",
         %{conn: conn, scope: scope} do
      version = Processes.current(scope.workspace)

      stages =
        Enum.map(version.document["stages"], fn
          %{"name" => "Shape"} = stage ->
            %{stage | "sequence" => [%{"workflow" => "shape-a-ticket"}], "outputs" => []}

          stage ->
            stage
        end)

      {:ok, _version} =
        Processes.save(scope, scope.workspace, %{version.document | "stages" => stages})

      starts!(scope, [@conflicts])

      asks = fn run, registered ->
        push_output!(run, registered, recommending_result())
        passed!(run)
      end

      work_item = scope |> shape_gate_fixture() |> end_run!(asks) |> reload()
      assert %WorkItem{stage_state: :waiting_answers} = work_item
      {number, _version} = changes!(work_item, start_id("conflicts"))

      # Another tab does not show it, so the reader has not seen it.
      {:ok, view, _html} = live(conn, page(scope, work_item) <> "/thread")
      refute has_element?(view, @since)

      {:ok, view, _html} = live(conn, page(scope, work_item) <> "/thread")
      view |> element("#work-item-tabs a", "Shape") |> render_click()
      assert has_element?(view, "#{@approve}[disabled]")
      assert line(view, "#{@since} h2") == "Changed since you last looked"
      assert has_element?(view, "#{@since}-runs-run-#{number}")
      assert line(view, "#{@since}-runs-approve") == "Approve also covers the change."

      # Back on the other tab and here again, the page still has it. Then the reader saw it.
      view |> element("#work-item-tabs-thread") |> render_click()
      view |> element("#work-item-tabs a", "Shape") |> render_click()
      assert has_element?(view, "#{@since}-runs-run-#{number}")
      refute has_element?(open(conn, scope, work_item), @since)
    end

    defp recommending_result do
      questions_result([
        %{
          "question" => "Which cards?",
          "options" => [
            %{"title" => "Both", "explanation" => "It fits.", "recommended" => true},
            %{"title" => "Neither", "explanation" => "It waits."}
          ]
        }
      ])
    end

    defp passed!(run) do
      {:ok, _version} =
        Stages.Artifacts.push_json(
          {:run, run},
          Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "verdict",
          %{"verdict" => "passed"},
          stage_id: run.stage_id
        )
    end

    test "lists a change that another process of the file made since the reader looked",
         %{conn: conn, scope: scope, work_item: work_item} do
      version = Processes.version_for(work_item)

      taken_in = %{
        "id" => Processes.process_id(work_item.workspace_id),
        "start" => %{"take_in" => true},
        "stages" => version.document["stages"]
      }

      fix = %{
        "id" => "pr_1s52kpm3y1",
        "name" => "Fix failed checks",
        "start" => %{"event" => "change.checks_failed"},
        "stages" => [
          %{
            "id" => "st_dv07zvw92x",
            "name" => "Fix",
            "sequence" => [%{"workflow" => "fix-checks"}],
            "gate" => %{"kind" => "none"}
          }
        ]
      }

      document =
        version.document
        |> Map.drop(["stages"])
        |> Map.merge(%{"schema" => "qory.process/v2", "processes" => [taken_in, fix]})

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      refute has_element?(open(conn, scope, work_item), @since)

      {number, _version} = changes!(work_item, fix["id"])
      view = open(conn, scope, work_item)
      assert line(view, "#{@since} h2") == "Changed since you last looked"

      assert line(view, "#{@since}-runs-run-#{number}") ==
               "What changed: Run #{number} fixed the failing checks."
    end

    test "lists the change of a process that a member started, by the process's name",
         %{conn: conn, scope: scope, work_item: work_item} do
      version = Processes.version_for(work_item)

      taken_in = %{
        "id" => Processes.process_id(work_item.workspace_id),
        "start" => %{"take_in" => true},
        "stages" => version.document["stages"]
      }

      release = %{
        "id" => "pr_3k8mwq5z2c",
        "name" => "Release",
        "start" => %{"member" => true},
        "stages" => [
          %{
            "id" => "st_7h2xn4c9pd",
            "name" => "Ship",
            "sequence" => [%{"workflow" => "release-it"}],
            "gate" => %{"kind" => "none"}
          }
        ]
      }

      document =
        version.document
        |> Map.drop(["stages"])
        |> Map.merge(%{"schema" => "qory.process/v2", "processes" => [taken_in, release]})

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      refute has_element?(open(conn, scope, work_item), @since)

      {number, _version} = changes!(work_item, release["id"])
      view = open(conn, scope, work_item)

      assert line(view, "#{@since}-runs-run-#{number}") ==
               "What changed: Run #{number} of Release."
    end

    test "has the sentence of the feedback", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@triage])
      {number, _version} = changes!(work_item, start_id("triage"))
      view = open(conn, scope, work_item)

      assert line(view, "#{@since}-runs-run-#{number}") ==
               "What changed: Run #{number} made the changes that were asked for."
    end

    test "is gone once a person approves the stage", %{scope: scope, work_item: work_item} do
      starts!(scope, [@conflicts])
      changes!(work_item, start_id("conflicts"))
      artifacts = Stages.Artifacts.list(reload(work_item))
      version = Processes.version_for(work_item)
      assert %{runs: [_one]} = Stages.changes_since(reload(work_item), artifacts, nil, version)

      {:ok, _work_item} =
        Stages.approve(scope, reload(work_item), nil, expect_stage: work_item.stage_id)

      assert Stages.changes_since(reload(work_item), artifacts, nil, version) == nil
    end
  end
end

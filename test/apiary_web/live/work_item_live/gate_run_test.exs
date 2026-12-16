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

  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Runs.Run
  alias Apiary.Stages.{GateDecision, Session}
  alias Apiary.WorkItems.WorkItem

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
  @changes "#work-item-stage-gate-ask-changes"
  @hold "#work-item-stage-gate-hold"
  @since "#work-item-stage-gate-since"

  setup :register_and_log_in_user

  setup %{scope: scope} do
    work_item = shape_gate_fixture(scope)
    change_request_fixture(work_item)
    %{work_item: work_item}
  end

  # The processes of `entries`, besides the taken-in one.
  defp starts!(scope, entries), do: starts_fixture(scope.workspace, entries)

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

  defp requests(work_item) do
    Repo.all(
      from d in GateDecision,
        where: d.work_item_id == ^work_item.id and d.kind == :request_changes
    )
  end

  describe "while a run goes on" do
    test "Approve is off, and Request changes gives the run the note", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@triage, @conflicts])
      {_run, number} = run!(work_item, start_id("triage"))
      view = open(conn, scope, work_item)

      assert line(view, @hold) ==
               "You can approve when Run #{number} ends. If you request changes now, " <>
                 "triage-review reads your note in that run."

      assert has_element?(view, "#{@approve}[disabled]")
      refute has_element?(view, "#{@changes}[disabled]")

      # A click sent all the same is refused.
      render_hook(view, "stage_approve", %{"seen" => work_item.stage_id, "note" => ""})
      assert %WorkItem{stage_id: stage_id, stage_state: :at_gate} = reload(work_item)
      assert stage_id == work_item.stage_id

      # The note starts no run, so no dialog opens.
      view |> element(@changes) |> render_click()
      refute has_element?(view, "#work-item-stage-gate-changes-go[disabled]")

      view
      |> form("#work-item-stage-gate-changes", %{"note" => "Round the total up."})
      |> render_submit()

      refute has_element?(view, "#spend-dialog")
      assert [%{note: "Round the total up."}] = requests(work_item)
      assert has_element?(view, @hold)

      # The run's end turns Approve on again, on the page as it is open.
      Repo.delete_all(GateDecision |> from(where: [kind: :request_changes]))
      end_run!(reload(work_item), nil)
      refute has_element?(view, @hold)
      refute has_element?(view, "#{@approve}[disabled]")
    end

    test "both are off where the run reads no note", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@conflicts])
      {_run, number} = run!(work_item, start_id("conflicts"))
      view = open(conn, scope, work_item)

      assert line(view, @hold) ==
               "You can approve or request changes when Run #{number} ends."

      assert has_element?(view, "#{@approve}[disabled]")
      assert has_element?(view, "#{@changes}[disabled]")

      render_hook(view, "stage_request_changes", %{
        "seen" => work_item.stage_id,
        "note" => "Round the total up.",
        "version" => ""
      })

      assert requests(work_item) == []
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
               "You can approve when Run #{number} ends. If you request changes now, " <>
                 "Analyze feedback reads your note in that run."
    end
  end

  test "Request changes with no run going on says that it runs the process", %{
    conn: conn,
    scope: scope,
    work_item: work_item
  } do
    starts!(scope, [@triage])
    view = open(conn, scope, work_item)
    refute has_element?(view, @hold)
    view |> element(@changes) |> render_click()

    view
    |> form("#work-item-stage-gate-changes", %{"note" => "Round the total up."})
    |> render_submit()

    assert line(view, "#spend-dialog-title") == "Request changes?"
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
      assert line(view, "#{@since} h3") == "Changed since you last looked"

      assert line(view, "#{@since}-run-#{conflict}") ==
               "What changed: Run #{conflict} merged the base and resolved a conflict."

      assert line(view, "#{@since}-run-#{checks}") ==
               "What changed: Run #{checks} fixed the failing checks."

      assert line(view, "#{@since}-run-#{merge}") == "What changed: Run #{merge} merged the base."

      assert has_element?(
               view,
               "#{@since}-run-#{conflict} a[href*='#{version.public_id}']",
               "What changed"
             )

      assert line(view, "#{@since}-yours") ==
               "Your approval of Explore stays on record for the work before the change."

      assert line(view, "#{@since}-approve") == "Approve also covers the change."

      member = member_fixture(scope).user
      view = open(log_in_user(build_conn(), member), scope, work_item)
      assert line(view, "#{@since} h3") == "Changed since Explore was last approved"
      refute has_element?(view, "#{@since}-yours")
      assert line(view, "#{@since}-approve") == "Approve also covers the change."
    end

    test "is since the reader last saw the gate asking, through a refresh, and gone once they look again",
         %{scope: scope, work_item: work_item} do
      starts!(scope, [@conflicts])
      member = log_in_user(build_conn(), member_fixture(scope).user)
      refute has_element?(open(member, scope, work_item), @since)

      {number, _version} = changes!(work_item, start_id("conflicts"))
      view = open(member, scope, work_item)
      assert line(view, "#{@since} h3") == "Changed since you last looked"
      assert has_element?(view, "#{@since}-run-#{number}")
      refute has_element?(view, "#{@since}-yours")

      send(view.pid, {:work_items_changed, [work_item.public_id]})
      assert has_element?(view, "#{@since}-run-#{number}")

      refute has_element?(open(member, scope, work_item), @since)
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
      assert line(view, "#{@since} h3") == "Changed since you last looked"

      assert line(view, "#{@since}-run-#{number}") ==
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

      assert line(view, "#{@since}-run-#{number}") == "What changed: Run #{number} of Release."
    end

    test "has the sentence of the feedback", %{
      conn: conn,
      scope: scope,
      work_item: work_item
    } do
      starts!(scope, [@triage])
      {number, _version} = changes!(work_item, start_id("triage"))
      view = open(conn, scope, work_item)

      assert line(view, "#{@since}-run-#{number}") ==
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

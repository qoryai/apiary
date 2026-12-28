defmodule ApiaryWeb.WorkItemLive.AcceptedGateTest do
  # The gate card at the last stage of a process, where that stage hands the change over
  # (`Apiary.Stages.AcceptedGate`): the change requests that count in the place of
  # Approve, their state after an adapter's event with no reload, and where Approve stays.
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.DeliveryFixtures
  import Apiary.StagesFixtures

  alias Apiary.{Artifacts, Facts, Processes, Repo, Stages}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.Version
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.Run
  alias Apiary.Stages.Session
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:factory, :workflow_model]

  @release "st_k9kpv17xmy"
  @card "#work-item-stage-gate"
  @url "https://code.example.com/acme/shop/pull/34"

  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
  @conflicts %{
    "id" => "conflicts",
    "workflow" => "resolve-conflicts",
    "when" => %{"event" => "change.conflicted"}
  }
  @delivered %{
    "name" => "pull-request",
    "base_view" => "structured",
    "deliver" => %{"send" => "end_of_run"},
    "json_schema" => %{"type" => "object"}
  }

  setup :register_and_log_in_user

  # A work item at Release's gate, the last stage, which hands over.
  setup %{scope: scope} do
    doc =
      "software"
      |> Processes.default_document()
      |> update_stage(@release, &Map.put(&1, "hands_over", true))

    {:ok, _version} = Processes.save(scope, scope.workspace, doc)
    work_item = shape_gate_fixture(scope)
    {:ok, _work_item} = Stages.enter(work_item, @release, :test)

    Repo.update_all(from(n in Node, where: n.id == ^work_item.adapter_id),
      set: [
        event_kinds: [
          %{"kind" => "change.accepted", "label" => "Accepted"},
          %{"kind" => "change.closed", "label" => "Closed"}
        ]
      ]
    )

    %{work_item: Stages.at_row(Repo.get!(WorkItem, work_item.id))}
  end

  # A change request that the work item's run opened, with its sent version.
  defp change!(work_item, attrs \\ []) do
    row =
      change_request_fixture(
        work_item,
        Keyword.merge(
          [adapter_id: work_item.adapter_id, external_ref: "#34", url: @url],
          attrs
        )
      )

    version =
      work_item
      |> artifact_fixture("pull-request", "t-1")
      |> version_fixture(1,
        writer: :run,
        run_id: newest_run(work_item).id,
        delivery: :delivered,
        delivery_adapter_id: work_item.adapter_id,
        delivery_collection_ref: row.collection,
        change_request_id: row.id
      )

    %{row: row, version: version}
  end

  defp report!(work_item, version, kind) do
    adapter = Repo.get!(Node, work_item.adapter_id)
    key_scope = %Scope{access_key: %AccessKey{node_id: adapter.id, node: adapter}}

    {:ok, :accepted} =
      Facts.report(key_scope, %{
        time: DateTime.utc_now(),
        kind: kind,
        key: "k",
        state: :open,
        summary: "The change request changed.",
        subject: {:change_request, version.public_id, version.delivery_collection_ref},
        comment: nil,
        url: nil
      })
  end

  # The harness of each process version of the workspace delivers `pull-request`.
  defp deliver!(scope) do
    template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [@delivered]}

    Repo.update_all(
      from(v in Processes.Version, where: v.workspace_id == ^scope.workspace.id),
      set: [template: template]
    )
  end

  # A run of the process `id` that goes on, with its number.
  defp run!(ctx, id) do
    starts_fixture(ctx.scope.workspace, [@triage, @conflicts])
    {:ok, run} = Repo.transact(fn -> Stages.queue_fact_run(ctx.work_item, start_id(id)) end)
    {run, Repo.one!(from r in Run, where: r.dispatch_run_id == ^run.id, select: r.number)}
  end

  defp open(%{conn: conn, scope: scope, work_item: work_item}) do
    {:ok, view, _html} =
      live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}")

    view
  end

  test "the change request is in the place of Approve, and Send stays", ctx do
    run!(ctx, "conflicts")
    end_run!(ctx.work_item, nil)
    %{row: row, version: version} = change!(ctx.work_item)
    view = open(ctx)
    line = "#{@card}-change-requests #{@card}-cr-#{row.public_id}"

    assert has_element?(view, "#{line} a[href='#{@url}']", "#34")
    assert has_element?(view, line, "Open, not handed over for review yet")
    refute has_element?(view, "#{@card}-approve-go")
    refute has_element?(view, "#{@card}-none")
    refute has_element?(view, "#{@card} h3", "Outputs")
    assert has_element?(view, "#work-item-feedback-send", "Send")
    refute render(view) =~ "approves next"
    refute render(view) =~ "approve next"

    # An Approve that an old page sends is refused, and the card stays.
    render_hook(view, "stage_approve", %{
      "seen" => @release,
      "note" => "",
      "number" => "#{ctx.work_item.number}"
    })

    assert %WorkItem{state: :exploring} = Repo.get!(WorkItem, ctx.work_item.id)
    assert has_element?(view, line)

    report!(ctx.work_item, version, "change.closed")
    assert has_element?(view, line, "Closed without merging")
    refute has_element?(view, "#{@card}-approve-go")
  end

  describe "the places of the change requests" do
    # The harness delivers `pull-request`, so the gate has a line for each version.
    setup ctx do
      {:ok, _type} =
        Artifacts.create_type(ctx.scope, ctx.scope.workspace, Map.delete(@delivered, "deliver"))

      deliver!(ctx.scope)
      :ok
    end

    # A version of `pull-request` for the place `path`, sent to a change request there
    # with the number `number`; with `fields` for the version in place of the sent ones.
    defp sent!(ctx, path, number, fields \\ nil) do
      content = %{
        "target" => %{
          "collection" => path,
          "address" => %{"system" => "code.example.com", "path" => path}
        }
      }

      {:ok, version} =
        Artifacts.push(
          {:run, live_stage_run!(ctx.work_item)},
          ctx.work_item,
          "pull-request",
          [
            %{
              filename: "pull-request.json",
              content_type: "application/json",
              binary: Jason.encode!(content)
            }
          ],
          stage_id: @release,
          name: "t-#{number}"
        )

      end_runs!(ctx.work_item)

      fields =
        fields ||
          [
            delivery: :delivered,
            delivery_adapter_id: ctx.work_item.adapter_id,
            delivery_collection_ref: path,
            change_request_id:
              change_request_fixture(ctx.work_item,
                adapter_id: ctx.work_item.adapter_id,
                collection: path,
                path: path,
                external_ref: "##{number}",
                url: "https://code.example.com/#{path}/pull/#{number}"
              ).id
          ]

      Repo.update_all(from(v in Version, where: v.id == ^version.id), set: fields)
      Repo.reload!(version)
    end

    defp places(view) do
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#{@card}-change-requests .q-cr-group")
      |> Enum.map(fn group ->
        text = &(group |> LazyHTML.query(&1) |> LazyHTML.text() |> String.trim())
        {text.(".q-cr-place"), text.("li bdi"), text.("li > span:last-child")}
      end)
    end

    test "one place is above its line, and the line of its version is left out", ctx do
      sent!(ctx, "example/shop", 36)
      view = open(ctx)

      assert places(view) == [{"example/shop", "#36", "Open, not handed over for review yet"}]
      refute has_element?(view, "#{@card}-line-0")
    end

    test "each of two places is above its line, one of them merged", ctx do
      merged = sent!(ctx, "example/shop", 36)
      sent!(ctx, "example/warehouse", 7)
      report!(ctx.work_item, merged, "change.accepted")
      view = open(ctx)

      assert Enum.sort(places(view)) == [
               {"example/shop", "#36", "Merged"},
               {"example/warehouse", "#7", "Open, not handed over for review yet"}
             ]

      refute has_element?(view, "#{@card}-line-0")
    end

    test "the line that says why a version was not sent stays", ctx do
      sent!(ctx, "example/shop", 36)

      sent!(ctx, "example/warehouse", 7,
        delivery: :failed,
        delivery_failure: :invalid,
        delivery_detail: "#"
      )

      view = open(ctx)

      assert places(view) == [{"example/shop", "#36", "Open, not handed over for review yet"}]

      assert has_element?(
               view,
               "#{@card}-line-0",
               "Pull request: example/warehouse · not sent: the version has a value"
             )

      refute has_element?(view, "#{@card}-line-1")
    end

    test "a card that lists no change request keeps the line of each version", ctx do
      sent!(ctx, "example/shop", 36, delivery: nil)
      view = open(ctx)

      assert has_element?(view, "#{@card}-line-0", "Pull request: example/shop")
      refute has_element?(view, "#{@card}-change-requests")
    end
  end

  test "the page shows the work item closed once the change request is accepted", ctx do
    %{version: version} = change!(ctx.work_item)
    view = open(ctx)
    assert has_element?(view, @card)

    report!(ctx.work_item, version, "change.accepted")
    refute has_element?(view, @card)
    assert %WorkItem{state: :closed} = Repo.get!(WorkItem, ctx.work_item.id)
  end

  test "Approve stays with no change request, and the stage says it has no outputs", ctx do
    view = open(ctx)
    assert has_element?(view, "#{@card}-approve-go")
    assert has_element?(view, "#{@card}-none", "This stage has no outputs.")
    refute has_element?(view, "#{@card}-change-requests")
  end

  test "Approve stays beside a change request that no event can report accepted", ctx do
    %{row: row} = change!(ctx.work_item)

    Repo.update_all(from(n in Node, where: n.id == ^ctx.work_item.adapter_id),
      set: [event_kinds: []]
    )

    view = open(ctx)
    assert has_element?(view, "#{@card}-cr-#{row.public_id}")
    assert has_element?(view, "#{@card}-approve-go")
  end

  test "the state is in the words of the workspace's type", ctx do
    change!(ctx.work_item, state: :closed, ended_at: DateTime.utc_now())

    Repo.update_all(from(w in Workspace, where: w.id == ^ctx.scope.workspace.id),
      set: [domain: "example"]
    )

    assert has_element?(open(ctx), "#{@card}-change-requests", "Closed without being accepted")
  end

  describe "what runs changed since the reader last looked" do
    # A run of a process that starts on a conflict, which made a version after the reader
    # saw the gate asking.
    defp changed!(ctx) do
      view = open(ctx)
      assert has_element?(view, @card)
      {run, _number} = run!(ctx, "conflicts")
      deliver!(ctx.scope)

      Repo.insert!(%Session{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        dispatch_run_id: run.id,
        sequence: 1,
        forager_session: 1,
        workflow: "resolve-conflicts",
        base: "merged",
        source: :list,
        list_entry_id: start_id("conflicts"),
        inserted_at: DateTime.utc_now()
      })

      ctx.work_item
      |> artifact_fixture("pull-request", "t-2")
      |> version_fixture(1,
        writer: :run,
        run_id: run.id,
        stage_id: @release,
        inserted_at: DateTime.utc_now()
      )

      end_run!(ctx.work_item, nil)
    end

    test "does not name Approve where change requests pass the gate", ctx do
      change!(ctx.work_item)
      changed!(ctx)
      view = open(ctx)

      assert has_element?(view, "#work-item-look-since", "resolved a conflict")
      refute has_element?(view, "#work-item-look-since-runs-approve")
      refute has_element?(view, @card, "Approve")
    end

    test "names Approve where a person passes the gate", ctx do
      changed!(ctx)
      view = open(ctx)

      assert has_element?(
               view,
               "#work-item-look-since-runs-approve",
               "Approve also covers the change."
             )
    end
  end

  describe "while a run goes on" do
    defp hold(view) do
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#{@card}-hold")
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end

    defp run_link(%{scope: %{organisation: organisation, workspace: workspace}}, number),
      do:
        ~s|#{@card}-hold a.text-accent[href="#{~p"/#{organisation}/#{workspace}/runs/#{number}"}"]|

    test "the card says when you can send comments, and names no Approve", ctx do
      change!(ctx.work_item)
      {_run, number} = run!(ctx, "conflicts")
      view = open(ctx)

      assert hold(view) == "You can send comments when Run #{number} ends."
      assert has_element?(view, run_link(ctx, number), "#{number}")
      assert has_element?(view, "#work-item-feedback-send[disabled]")
      refute has_element?(view, "#{@card}-approve-go")
    end

    test "the card names the workflow that reads your note, and no Approve", ctx do
      change!(ctx.work_item)
      {_run, number} = run!(ctx, "triage")
      view = open(ctx)

      assert hold(view) ==
               "If you send comments now, triage-review reads them in Run #{number}."

      assert has_element?(view, run_link(ctx, number), "#{number}")
      assert has_element?(view, "#work-item-feedback-stage textarea")
      refute has_element?(view, "#{@card}-approve-go")
    end

    test "the card names Approve where a person passes the gate", ctx do
      {_run, number} = run!(ctx, "conflicts")
      view = open(ctx)

      assert hold(view) == "You can approve or send comments when Run #{number} ends."
      assert has_element?(view, "#{@card}-approve-go[disabled]")
    end

    test "a reader who may not decide gets no line", ctx do
      change!(ctx.work_item)
      run!(ctx, "conflicts")
      viewer = Apiary.OrganisationsFixtures.member_fixture(ctx.scope).user

      ctx.scope.workspace
      |> Processes.current()
      |> then(fn version ->
        document =
          update_in(
            version.document,
            ["processes", Access.at(0), "stages", Access.all()],
            &Map.put(&1, "gate", %{
              "kind" => "person",
              "approvers" => %{"members" => [ctx.scope.user.id]}
            })
          )

        version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      end)

      view = open(%{ctx | conn: log_in_user(build_conn(), viewer)})
      assert has_element?(view, "#{@card}-change-requests")
      refute has_element?(view, "#{@card}-hold")
    end
  end
end

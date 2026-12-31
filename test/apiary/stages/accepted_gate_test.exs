defmodule Apiary.Stages.AcceptedGateTest do
  # The gate that its change requests pass (`Apiary.Stages.AcceptedGate`): the last stage
  # of a process, where that stage hands the change over. The adapter's events
  # (`Apiary.Facts.report/2`), the entry into the stage, the minute's sweep
  # (`Apiary.Stages.AcceptedSweep`) and a member's Approve, on a work item with the change
  # requests its runs sent. Not async: the store's root is the application's setting.
  use Apiary.DataCase, async: false

  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, ChangeRequests, Facts, Processes, Stages, WorkItems}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Connection
  alias Apiary.Artifacts.{Delivery, Version}
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.{ChangeRequest, Links}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Organisation
  alias Apiary.Runs.Run
  alias Apiary.Stages.{AcceptedGate, AcceptedSweep, GateDecision}
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}

  @moduletag :tmp_dir
  @moduletag needs: [:workflow_model, :factory]

  @explore "st_r79kph11eg"
  @review "st_r4hand0ve1"
  @ship "st_r4sh1p0000"
  @kinds [
    %{"kind" => "change.accepted", "label" => "Accepted"},
    %{"kind" => "change.closed", "label" => "Closed"},
    %{"kind" => "change.checks_failed", "label" => "Checks failed"}
  ]

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    %{scope: scope} = sign_up_fixture()
    {:ok, _version} = Processes.save(scope, scope.workspace, document(@ship))

    # The run of Explore, which every change request of the work item comes from, ended.
    work_item = end_run!(taken_in_fixture(scope), understood_result())
    %{adapter_id: adapter_id} = target = WorkItem.target(work_item)
    collection = target_candidate!(work_item)

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^adapter_id), set: [event_kinds: @kinds])

    adapter = Repo.get!(Node, adapter_id)

    %{
      scope: scope,
      work_item: work_item,
      run: newest_run(work_item),
      adapter: adapter,
      key_scope: %Scope{access_key: %AccessKey{node_id: adapter.id, node: adapter}},
      collection: collection,
      place: target.collection_external_ref
    }
  end

  # Explore, which runs a workflow, then Review and Ship, with no workflow; `hands_over`
  # on the stage `mark`.
  defp document(mark) do
    %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        stage(@explore, "Explore", mark, %{
          "sequence" => [%{"workflow" => "explore-a-ticket"}],
          "outputs" => [%{"type" => "proposal", "required" => true}]
        }),
        stage(@review, "Review", mark),
        stage(@ship, "Ship", mark)
      ]
    }
  end

  defp stage(id, name, mark, fields \\ %{}) do
    %{
      "id" => id,
      "name" => name,
      "inputs" => [],
      "sequence" => [],
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }
    |> Map.merge(fields)
    |> Map.merge(if(id == mark, do: %{"hands_over" => true}, else: %{}))
  end

  defp at!(work_item, stage_id) do
    {:ok, _work_item} = Stages.enter(work_item, stage_id, :test)
    reload(work_item)
  end

  defp reload(work_item), do: Stages.at_row(Repo.get!(WorkItem, work_item.id))

  # A change request that a run of the work item opened, with its version `number` of the
  # artifact `name`, sent to the adapter at `collection` and answered with an address.
  # `run`, `artifact`, `state` and the fields of the version in `sent` override.
  defp change!(ctx, name, opts \\ []) do
    collection = Keyword.get(opts, :collection, ctx.place)
    artifact = opts[:artifact] || artifact_fixture(ctx.work_item, "pull-request", name)
    number = Keyword.get(opts, :number, 1)
    url = Keyword.get(opts, :url, "https://code.example.com/#{name}/#{number}")

    row =
      change_request_fixture(ctx.work_item,
        adapter_id: ctx.adapter.id,
        collection: collection,
        external_ref: url && "#{name}-#{number}",
        url: url,
        state: Keyword.get(opts, :state, :open),
        ended_at: if(opts[:state], do: DateTime.utc_now())
      )

    version =
      version_fixture(
        artifact,
        number,
        Keyword.merge(
          [
            writer: :run,
            run_id: Keyword.get(opts, :run, ctx.run).id,
            delivery: :delivered,
            delivery_adapter_id: ctx.adapter.id,
            delivery_collection_ref: collection,
            change_request_id: row.id
          ],
          Keyword.get(opts, :sent, [])
        )
      )

    %{row: row, version: version, artifact: artifact}
  end

  # The adapter's event of the change request of `change`, or of the seen row `change`.
  defp report!(ctx, change, kind, opts) do
    subject =
      case change do
        %{version: version} ->
          {:change_request, version.public_id, version.delivery_collection_ref}

        %ChangeRequest{} = seen ->
          {:change_ref, seen.collection, seen.external_ref}
      end

    assert Facts.report(ctx.key_scope, %{
             time: Keyword.get(opts, :at, DateTime.utc_now()),
             kind: kind,
             key: Keyword.get(opts, :key, "k"),
             state: Keyword.get(opts, :state, :open),
             summary: "The change request changed.",
             subject: subject,
             comment: nil,
             url: nil
           }) == {:ok, :accepted}
  end

  defp accepted!(ctx, change, opts \\ []), do: report!(ctx, change, "change.accepted", opts)
  defp sweep!, do: assert(AcceptedSweep.perform(nil, %Oban.Job{}) == :ok)

  defp gate(ctx), do: Stages.status(ctx.work_item, ctx.scope).gate

  defp approve(ctx),
    do: Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @ship)

  defp decisions(ctx, stage_id \\ @ship) do
    Repo.all(
      from d in GateDecision,
        where: d.work_item_id == ^ctx.work_item.id and d.stage_id == ^stage_id,
        where: d.kind == :approve,
        order_by: d.inserted_at
    )
  end

  defp assert_passed(ctx) do
    work_item = reload(ctx.work_item)
    assert %WorkItem{state: :closed, stage_id: @ship, stage_state: :done} = work_item
    assert work_item.closed_by_id == nil
    assert [%GateDecision{automatic: true, user_id: nil, note: nil} = decision] = decisions(ctx)
    decision
  end

  defp assert_waits(ctx, stage_id \\ @ship) do
    assert %WorkItem{state: :exploring, stage_id: ^stage_id, stage_state: :at_gate} =
             reload(ctx.work_item)

    assert decisions(ctx, stage_id) == []
  end

  describe "at?/2" do
    test "is a person's gate of a marked stage that is the last of its process" do
      doc = document(@ship)
      last = List.last(doc["stages"])
      assert AcceptedGate.at?(doc, last)
      assert AcceptedGate.at?(%Processes.Version{document: doc}, last)

      refute AcceptedGate.at?(doc, Enum.at(doc["stages"], 1))
      refute AcceptedGate.at?(document(nil), List.last(document(nil)["stages"]))
      refute AcceptedGate.at?(nil, last)

      earlier = document(@review)
      refute AcceptedGate.at?(earlier, Enum.at(earlier["stages"], 1))

      none = update_stage(doc, @ship, &Map.put(&1, "gate", %{"kind" => "none"}))
      refute AcceptedGate.at?(none, List.last(none["stages"]))
    end

    test "is by the stage's process, of a file with more than one" do
      side = stage("st_7h2xn4c9pd", "Fix", "st_7h2xn4c9pd")

      doc = %{
        "schema" => "qory.process/v2",
        "processes" => [
          %{"id" => "pr_7whv0xsbsg", "stages" => document(@ship)["stages"]},
          %{"id" => "pr_3k8mwq5z2c", "stages" => [side]}
        ]
      }

      assert AcceptedGate.at?(doc, side)
      assert AcceptedGate.at?(doc, List.last(document(@ship)["stages"]))
    end
  end

  describe "an accepted change request" do
    test "passes the gate in the event's transaction, and the work item closes", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      assert_waits(ctx)
      :ok = WorkItems.subscribe(ctx.scope)

      accepted!(ctx, change)

      decision = assert_passed(ctx)
      assert decision.take_in == ctx.work_item.take_in
      # What Approve records there: the stage has no outputs.
      assert decision.versions == []

      public_id = ctx.work_item.public_id
      assert_receive {:work_items_changed, [^public_id]}

      # No person acted, so the trail has no approval.
      refute Repo.exists?(
               from e in Entry,
                 where: e.subject_id == ^ctx.work_item.id,
                 where: fragment("?->>'change' = 'approve'", e.details)
             )
    end

    test "passes the gate on entry, where it was accepted before", ctx do
      change = change!(ctx, "shop")
      accepted!(ctx, change)
      assert %WorkItem{state: :exploring, stage_id: @explore} = reload(ctx.work_item)

      at!(ctx.work_item, @review)
      assert_waits(ctx, @review)

      assert {:ok, %WorkItem{state: :closed}} =
               Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @review)

      assert_passed(ctx)
      assert [%GateDecision{automatic: false}] = decisions(ctx, @review)
    end

    test "passes the gate when the last of two is accepted", ctx do
      shop = change!(ctx, "shop")
      api = change!(ctx, "api", collection: "R_api")
      at!(ctx.work_item, @ship)

      accepted!(ctx, shop)
      sweep!()
      assert_waits(ctx)

      assert %{approvable?: false, passes: :waiting, change_requests: groups} = gate(ctx)
      lines = for group <- groups, line <- group.lines, do: {line.ref, line.state}

      assert Enum.sort(lines) == [
               {"api-1", :open},
               {"shop-1", :accepted}
             ]

      accepted!(ctx, api)
      assert_passed(ctx)
    end

    test "reported late passes the gate too", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      accepted!(ctx, change, at: DateTime.add(DateTime.utc_now(), -2, :day))
      assert_passed(ctx)
    end

    test "closed without being accepted passes nothing, and reopened waits again", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)

      report!(ctx, change, "change.closed", at: ~U[2026-12-01 09:00:00.000000Z])
      sweep!()
      assert_waits(ctx)
      assert %{approvable?: false, change_requests: [%{lines: [%{state: :closed}]}]} = gate(ctx)
      assert approve(ctx) == {:error, :stage_changed}

      report!(ctx, change, "change.closed",
        at: ~U[2026-12-01 10:00:00.000000Z],
        state: :cleared
      )

      sweep!()
      assert_waits(ctx)
      assert %{approvable?: false, change_requests: [%{lines: [%{state: :open}]}]} = gate(ctx)

      accepted!(ctx, change, at: ~U[2026-12-01 11:00:00.000000Z])
      assert_passed(ctx)
    end

    test "in place of a closed one passes the gate after a move back", ctx do
      closed = change!(ctx, "shop", state: :closed)
      at!(ctx.work_item, @ship)
      assert_waits(ctx)

      {:ok, _work_item} =
        Stages.move(ctx.scope, reload(ctx.work_item), @review, nil, expect_stage: @ship)

      new = change!(ctx, "shop", artifact: closed.artifact, number: 2)
      at!(ctx.work_item, @ship)
      assert [%{lines: [%{ref: "shop-2", state: :open}]}] = gate(ctx).change_requests

      accepted!(ctx, new)
      assert_passed(ctx)
    end

    test "of an earlier take in does not count", ctx do
      change!(ctx, "shop", state: :accepted)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [take_in: ctx.work_item.take_in + 1]
        )

      at!(ctx.work_item, @ship)
      sweep!()
      assert_waits(ctx)
      assert %{approvable?: true, change_requests: []} = gate(ctx)
    end

    test "that the work item was taken in from counts", ctx do
      row =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.adapter.id,
          collection: ctx.collection.external_ref
        )

      work_item = source_work_item_fixture(ctx.scope, row)
      :ok = update_work_item!(work_item.id, take_in: 1)
      ctx = %{ctx | work_item: work_item}
      at!(work_item, @ship)
      assert_waits(ctx)
      assert %{approvable?: false, change_requests: [%{lines: [%{state: :open}]}]} = gate(ctx)

      accepted!(ctx, row)
      assert_passed(ctx)
    end

    test "after the ticket closed changes nothing", ctx do
      change = change!(ctx, "shop")
      work_item = at!(ctx.work_item, @ship)

      # As a post of the source closes the ticket's work item (`Apiary.Sources.Ingest`).
      {:ok, {:ok, _workspace_ids}} =
        Repo.transaction(fn ->
          WorkItems.close_locked([work_item], {:instance, "ticket_closed"}, DateTime.utc_now())
        end)

      closed = reload(work_item)
      assert closed.state == :closed
      accepted!(ctx, change)
      sweep!()
      assert reload(work_item) == closed
      assert decisions(ctx) == []
    end
  end

  describe "a change request that a person linked" do
    setup ctx do
      row =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.adapter.id,
          collection: ctx.collection.external_ref
        )

      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, row)
      %{linked: row}
    end

    test "alone keeps Approve, and never passes the gate", ctx do
      at!(ctx.work_item, @ship)
      accepted!(ctx, ctx.linked)
      sweep!()
      assert_waits(ctx)
      assert %{approvable?: true, passes: :person, change_requests: []} = gate(ctx)

      assert {:ok, %WorkItem{state: :closed}} = approve(ctx)
      assert [%GateDecision{automatic: false}] = decisions(ctx)
    end

    test "open does not hold the gate", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      accepted!(ctx, change)
      assert_passed(ctx)
    end
  end

  describe "the sweep" do
    test "passes the gate after the run that held the draft ends", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      writing_run!(ctx)

      accepted!(ctx, change)
      sweep!()
      assert_waits(ctx)

      end_runs!(ctx.work_item)
      assert_waits(ctx)
      sweep!()
      assert_passed(ctx)
    end

    test "waits for the change request that the run which held the draft opened", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      run = writing_run!(ctx)
      accepted!(ctx, change)
      new = change!(ctx, "shop", artifact: change.artifact, number: 2, run: run)
      end_runs!(ctx.work_item)

      sweep!()
      assert_waits(ctx)

      accepted!(ctx, new)
      assert_passed(ctx)
    end

    test "passes the gate after a reply matches one already accepted", ctx do
      change = change!(ctx, "shop", url: nil)

      seen_change_request_fixture(ctx.scope.organisation.id,
        adapter_id: ctx.adapter.id,
        collection: ctx.place,
        external_ref: "34",
        url: "https://code.example.com/p/34",
        state: :accepted,
        ended_at: DateTime.utc_now()
      )

      at!(ctx.work_item, @ship)
      address = %{"ref" => "34", "url" => "https://code.example.com/p/34"}
      assert ChangeRequests.addressed(change.row.id, address) == {:folded, change.row.id}

      sweep!()
      assert_passed(ctx)
    end

    test "passes a work item that waits already, once", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)

      Repo.update_all(from(c in ChangeRequest, where: c.id == ^change.row.id),
        set: [state: :accepted, ended_at: DateTime.utc_now()]
      )

      sweep!()
      sweep!()
      assert_passed(ctx)
    end

    test "goes on where one work item fails", ctx do
      change!(ctx, "shop", state: :accepted)
      at_gate!(ctx)

      broken = end_run!(taken_in_fixture(ctx.scope), understood_result())
      change!(%{ctx | work_item: broken, run: newest_run(broken)}, "api", state: :accepted)
      at_gate!(%{ctx | work_item: broken})

      Repo.query!("""
      CREATE FUNCTION pg_temp.refuse_close() RETURNS trigger LANGUAGE plpgsql AS
      $$ BEGIN RAISE EXCEPTION 'refused'; END $$
      """)

      Repo.query!("""
      CREATE TRIGGER refuse_close BEFORE UPDATE OF state ON work_items
      FOR EACH ROW WHEN (NEW.number = #{broken.number}) EXECUTE FUNCTION pg_temp.refuse_close()
      """)

      log = ExUnit.CaptureLog.capture_log(fn -> sweep!() end)
      assert log =~ "work_item=#{broken.id}"
      assert_waits(%{ctx | work_item: broken})
      assert_passed(ctx)
    end

    test "is in the crontab, every minute" do
      crontab = Application.get_env(:apiary, Oban)[:crontab]
      assert {"* * * * *", AcceptedSweep} in crontab
    end
  end

  # A run of the work item's stage that goes on, and may write its draft.
  defp writing_run!(ctx) do
    run = live_stage_run!(ctx.work_item)

    # A run whose harness is not read yet counts as one that writes.
    Repo.insert!(%RunHarness{dispatch_run_id: run.id, state: :pending})
    run
  end

  # The work item at Ship's gate with no step, as one that waited there before Qory Apiary
  # passed such gates.
  defp at_gate!(ctx) do
    {_count, _rows} =
      Repo.update_all(from(p in WorkItemProcess, where: p.work_item_id == ^ctx.work_item.id),
        set: [stage_id: @ship, stage_state: :at_gate]
      )
  end

  describe "a check of Approve" do
    test "keeps the gate waiting while a blocking finding is open", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      run = live_stage_run!(ctx.work_item)
      blocking_finding!(run, "The total is wrong")
      end_runs!(ctx.work_item)

      accepted!(ctx, change)
      sweep!()
      assert_waits(ctx)
      # The event is kept.
      assert Repo.get!(ChangeRequest, change.row.id).state == :accepted
      assert %Fact{state: :open} = Repo.get_by!(Fact, change_request_id: change.row.id)
      assert %{approvable?: false, passes: :accepted} = gate(ctx)
    end

    test "keeps the gate waiting while a required output is missing", ctx do
      doc =
        update_stage(
          document(@ship),
          @ship,
          &Map.put(&1, "outputs", [%{"type" => "walkthrough", "required" => true}])
        )

      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, doc)
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      accepted!(ctx, change)
      sweep!()
      assert_waits(ctx)
    end
  end

  describe "a refusal after the approval is written" do
    test "leaves no approval, and the next sweep passes the gate", ctx do
      # Ship's run wrote a version that the approval sends, and its file cannot be read.
      delivered = %{
        "name" => "pull-request",
        "base_view" => "structured",
        "deliver" => %{"send" => "after_gate"},
        "json_schema" => %{"type" => "object"}
      }

      doc =
        update_stage(
          document(@ship),
          @ship,
          &Map.put(&1, "outputs", [%{"type" => "pull-request", "required" => false}])
        )

      {:ok, _type} =
        Artifacts.create_type(ctx.scope, ctx.scope.workspace, Map.delete(delivered, "deliver"))

      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, doc)
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)

      written =
        stage_version!(ctx.work_item, "pull-request", [
          %{
            filename: "pull-request.json",
            content_type: "application/json",
            binary: Jason.encode!(%{"target" => %{"collection" => ctx.place}, "title" => "Fix"})
          }
        ])

      Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^written.run_id),
        set: [run_documents: ~s({"access":"write"})]
      )

      # What the harness of its run delivers.
      Repo.update_all(from(d in DispatchRun, where: d.id == ^written.run_id),
        set: [
          harness_record: %{
            "commit" => String.duplicate("a", 40),
            "artifact_types" => [delivered]
          }
        ]
      )

      end_runs!(ctx.work_item)
      at_gate!(ctx)
      [file] = Repo.preload(written, files: Artifacts.files_query()).files
      {:ok, path} = Artifacts.open_file(file)
      File.rename!(path, path <> ".away")

      accepted!(ctx, change)
      assert_waits(ctx, @ship)
      assert decisions(ctx) == []

      # The event itself is kept.
      assert %{state: :accepted} = Repo.reload!(change.row)

      File.rename!(path <> ".away", path)
      sweep!()
      assert assert_passed(ctx).versions == [written.public_id]
    end
  end

  describe "Approve" do
    test "stays at a marked stage that is not the last", ctx do
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document(@review))
      change = change!(ctx, "shop")
      at!(ctx.work_item, @review)
      accepted!(ctx, change)
      sweep!()
      assert_waits(ctx, @review)
      assert %{approvable?: true, change_requests: []} = gate(ctx)

      assert {:ok, %WorkItem{stage_id: @ship}} =
               Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @review)
    end

    test "stays at the last stage where it is not marked", ctx do
      {:ok, _version} = Processes.save(ctx.scope, ctx.scope.workspace, document(nil))
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      accepted!(ctx, change)
      sweep!()
      assert_waits(ctx)
      assert %{approvable?: true, change_requests: []} = gate(ctx)
    end

    test "stays with no change request", ctx do
      at!(ctx.work_item, @ship)
      sweep!()
      assert_waits(ctx)
      assert %{approvable?: true, passes: :person, change_requests: []} = gate(ctx)
      assert {:ok, %WorkItem{state: :closed}} = approve(ctx)
      assert [%GateDecision{automatic: false}] = decisions(ctx)
    end

    test "stays where the sending failed for good, and not while it is tried again", ctx do
      change =
        change!(ctx, "shop",
          url: nil,
          sent: [delivery: :failed, delivery_failure: :invalid, delivery_at: DateTime.utc_now()]
        )

      at!(ctx.work_item, @ship)
      sweep!()
      assert_waits(ctx)
      assert %{approvable?: true, passes: :person, change_requests: []} = gate(ctx)

      set_version!(change, delivery_failure: :unreachable, delivery_failed_at: DateTime.utc_now())

      assert Delivery.standing(Repo.get!(Version, change.version.id), DateTime.utc_now()) ==
               :trying

      assert %{approvable?: false, passes: :waiting} = gate(ctx)

      set_version!(change, delivery_failure: :invalid)
      assert {:ok, %WorkItem{state: :closed}} = approve(ctx)
    end

    test "stays where the adapter is gone, or reports no change request accepted", ctx do
      change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      node = from(n in Node, where: n.id == ^ctx.adapter.id)
      assert %{approvable?: false} = gate(ctx)

      Repo.update_all(node, set: [event_kinds: tl(@kinds)])
      assert %{approvable?: true, change_requests: [%{lines: [%{state: :open}]}]} = gate(ctx)

      Repo.update_all(node, set: [event_kinds: @kinds, deleted_at: DateTime.utc_now()])
      assert %{approvable?: true} = gate(ctx)
    end

    test "stays while the adapter is not connected, as its events count for nothing", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      assert %{approvable?: false} = gate(ctx)

      connection =
        from c in Connection,
          where: c.organisation_id == ^ctx.scope.organisation.id,
          where: c.adapter_id == ^ctx.adapter.id

      Repo.update_all(connection,
        set: [state: :ended, ended_at: DateTime.utc_now(), ended_reason: :adapter_reported]
      )

      accepted!(ctx, change)
      assert_waits(ctx, @ship)
      assert %{approvable?: true, change_requests: [%{lines: [%{state: :open}]}]} = gate(ctx)

      assert {:ok, _work_item} = approve(ctx)
    end

    test "stays while the organisation is out of use, as events count for nothing then", ctx do
      change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      assert {:waiting, [_row]} = read(ctx)

      Repo.update_all(from(o in Organisation, where: o.id == ^ctx.scope.organisation.id),
        set: [
          deletion_marked_at: DateTime.utc_now(),
          purge_after: DateTime.utc_now(),
          purge_trigger: "grace_period"
        ]
      )

      assert {:person, [_row]} = read(ctx)
    end

    defp read(ctx) do
      version = Processes.current(ctx.scope.workspace)
      AcceptedGate.read(reload(ctx.work_item), version, Processes.stage(version, @ship))
    end

    test "is asked of the owner only while no change request may still be accepted", ctx do
      waiting = fn -> Apiary.WorkItems.Standing.waiting(ctx.scope).ids end
      %{row: row} = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      assert waiting.() == []

      # Its adapter is gone, so nothing says that it is accepted.
      row |> Ecto.Changeset.change(adapter_id: nil) |> Repo.update!()
      assert waiting.() == [ctx.work_item.id]
    end

    test "from an old page is refused while the change requests pass the gate", ctx do
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)
      assert approve(ctx) == {:error, :stage_changed}
      assert_waits(ctx)

      accepted!(ctx, change)
      assert {:error, _refusal} = approve(ctx)
      assert_passed(ctx)
    end
  end

  defp set_version!(change, fields) do
    {1, _rows} =
      Repo.update_all(from(v in Version, where: v.id == ^change.version.id), set: fields)
  end

  describe "the approval" do
    test "lists the versions that Approve lists, and does not read as a gate none", ctx do
      doc =
        update_stage(
          document(@ship),
          @ship,
          &Map.put(&1, "outputs", [%{"type" => "release-notes", "required" => true}])
        )

      {:ok, _type} =
        Artifacts.create_type(ctx.scope, ctx.scope.workspace, %{
          "name" => "release-notes",
          "base_view" => "structured",
          "json_schema" => %{"type" => "object"}
        })

      {:ok, version} = Processes.save(ctx.scope, ctx.scope.workspace, doc)
      change = change!(ctx, "shop")
      at!(ctx.work_item, @ship)

      notes =
        stage_version!(ctx.work_item, "release-notes", [
          %{filename: "notes.json", content_type: "application/json", binary: "{}"}
        ])

      end_runs!(ctx.work_item)
      at_gate!(ctx)
      accepted!(ctx, change)

      assert assert_passed(ctx).versions == [notes.public_id]

      assert %{versions: [%{approvals: [approval]}]} =
               Enum.find(
                 Stages.artifact_index(reload(ctx.work_item)),
                 &(&1.type == "release-notes")
               )

      assert %{automatic: true, gate_none: false, user_id: nil} = approval

      # The stage's page shows the versions of its approval, and not one written later.
      Repo.insert!(%Version{
        artifact_id: notes.artifact_id,
        organisation_id: notes.organisation_id,
        workspace_id: notes.workspace_id,
        public_id: Apiary.PublicId.generate(Version.prefix()),
        number: notes.number + 1,
        writer: :run,
        run_id: notes.run_id,
        stage_id: @ship,
        inserted_at: DateTime.utc_now()
      })

      assert [%{type: "release-notes", version: %{public_id: id}}] =
               Stages.gate_frames(reload(ctx.work_item), version, @ship)

      assert id == notes.public_id
    end
  end

  describe "the last stage of another process" do
    @check "st_7h2xn4c9pc"
    @fix "st_7h2xn4c9pd"
    @fixes "pr_3k8mwq5z2c"
    @next "pr_3k8mwq5z2d"

    # The current file with two processes beside Deliver: Fix failed checks, whose last
    # stage hands over, and the one that it starts once it passed.
    setup ctx do
      version = Processes.current(ctx.scope.workspace)

      side = fn id, name, stages ->
        %{"id" => id, "name" => name, "start" => %{"member" => true}, "stages" => stages}
      end

      document =
        version.document
        |> Map.drop(["stages"])
        |> Map.merge(%{
          "schema" => "qory.process/v2",
          "processes" => [
            %{
              "id" => Processes.process_id(ctx.scope.workspace.id),
              "name" => "Deliver",
              "start" => %{"take_in" => true},
              "stages" => document(nil)["stages"]
            },
            @fixes
            |> side.("Fix failed checks", [
              stage(@check, "Check", nil),
              stage(@fix, "Fix", @fix)
            ])
            |> Map.put("then", %{"passed" => %{"process" => @next, "stage" => "st_7h2xn4c9pf"}}),
            side.(@next, "Look again", [
              stage("st_7h2xn4c9pf", "Look", nil, %{
                "sequence" => [%{"workflow" => "look-again"}]
              })
            ])
          ]
        })

      version |> Ecto.Changeset.change(document: document) |> Repo.update!()
      :ok
    end

    defp side_row!(ctx, stage_id) do
      Repo.insert!(%WorkItemProcess{
        organisation_id: ctx.work_item.organisation_id,
        workspace_id: ctx.work_item.workspace_id,
        work_item_id: ctx.work_item.id,
        process_id: @fixes,
        stage_id: stage_id,
        stage_state: :at_gate,
        stage_round: 1,
        stage_entry: 0,
        stage_loop_rounds: %{},
        stage_entered_at: DateTime.utc_now()
      })
    end

    defp assert_row_passed(ctx, row) do
      assert %WorkItemProcess{ended_at: %DateTime{}, stage_state: :done} = Repo.reload!(row)
      assert %WorkItem{state: :exploring, stage_id: @explore} = reload(ctx.work_item)
      assert [%GateDecision{automatic: true}] = decisions(ctx, @fix)

      # The work item itself moved nowhere.
      refute Repo.exists?(
               from d in GateDecision,
                 where: d.work_item_id == ^ctx.work_item.id and d.kind == :move
             )

      # What it starts, once.
      assert [%WorkItemProcess{chain: 1}] =
               Repo.all(
                 from p in WorkItemProcess,
                   where: p.work_item_id == ^ctx.work_item.id and p.process_id == @next
               )
    end

    test "ends that process alone, and starts what follows it", ctx do
      row = side_row!(ctx, @fix)
      accepted!(ctx, change!(ctx, "shop"))
      assert_row_passed(ctx, row)
    end

    test "passes on entry too, and starts what follows it once", ctx do
      accepted!(ctx, change!(ctx, "shop"))
      row = side_row!(ctx, @check)
      sweep!()

      at = Stages.at_row(reload(ctx.work_item), row)
      assert {:ok, _work_item} = Stages.approve(ctx.scope, at, nil, expect_stage: @check)
      assert_row_passed(ctx, row)
    end
  end
end

defmodule Apiary.Artifacts.HandoverTest do
  # Whether a work item is handed over for review (`Apiary.Processes.handed_over?/2`), the
  # `handed_over` of its change request's entry, and the entry written again when that or
  # the outcome of its verification changes (`Apiary.Artifacts.Handover`), through the
  # writers of a work item's stage and of its workspace's process and through the
  # adapter's replies.
  # Not async: the store's root is the application's setting.
  use Apiary.DataCase, async: false

  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Stages}
  alias Apiary.Adapters.{Collection, Feed}
  alias Apiary.Artifacts.{ChangeOutcome, Delivery, Handover, Version}
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.ChangeRequest, as: Row
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Run, Target}
  alias Apiary.WorkItems.WorkItem

  @moduletag :tmp_dir
  @moduletag needs: [:workflow_model, :factory]

  @explore "st_r79kph11eg"
  @review "st_r4hand0ve1"
  @ship "st_r4sh1p0000"

  @created %{"action" => "created", "address" => %{"url" => "https://forge.example.com/p/7"}}

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    %{scope: scope} = sign_up_fixture()

    {:ok, _type} =
      Artifacts.create_type(scope, scope.workspace, %{
        "name" => "pull-request",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    version = save!(scope, document(@review))
    deliver!(version, "after_gate")

    work_item = taken_in_fixture(scope)
    %{adapter_id: adapter_id} = target = WorkItem.target(work_item)
    # The workspace's row of the target, which a send needs.
    target_id = Target.id_of(work_item.organisation_id, work_item.workspace_id, target)
    collection = target_candidate!(work_item)

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^adapter_id),
        set: [change_kinds: ["pull-request"]]
      )

    %{
      scope: scope,
      version: version,
      work_item: work_item,
      adapter: Repo.get!(Node, adapter_id),
      collection: collection,
      target_id: target_id,
      content: %{
        "target" => %{"collection" => target.collection_external_ref},
        "title" => "Keep the sale price in the basket"
      }
    }
  end

  # A process of Explore, which may deliver `pull-request`, then Review and Ship, two
  # stages with no workflow, with `hands_over: true` on the stage `mark` (nil for none).
  defp document(mark) do
    %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        stage(@explore, "Explore", [%{"workflow" => "explore-a-ticket"}], mark, %{
          "outputs" => [
            %{"type" => "proposal", "required" => true},
            %{"type" => "pull-request", "required" => false},
            %{"type" => "verification", "required" => false}
          ]
        }),
        stage(@review, "Review", [], mark),
        stage(@ship, "Ship", [], mark)
      ]
    }
  end

  defp stage(id, name, sequence, mark, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" => [],
        "gate" => %{"kind" => "person", "approvers" => "members"}
      },
      if(id == mark, do: Map.put(extra, "hands_over", true), else: extra)
    )
  end

  defp save!(scope, document) do
    {:ok, version} = Processes.save(scope, scope.workspace, document)
    version
  end

  # The process version's record delivers `pull-request` with `send`.
  defp deliver!(version, send) do
    delivered = %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => send},
      "json_schema" => %{"type" => "object"}
    }

    {1, _rows} =
      Repo.update_all(from(v in Processes.Version, where: v.id == ^version.id),
        set: [template: %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}]
      )
  end

  # The registered run with the access level `write` in its documents.
  @write %{run_documents: ~s({"access":"write"})}

  # The end of Explore's run, which pushes its proposal and `content` as a `pull-request`.
  defp push_change(content) do
    fn run, registered ->
      push_result!(run, registered, understood_result())

      {:ok, _version} =
        Stages.Artifacts.push(
          {:run, run},
          Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
          "pull-request",
          [pull_request_file(content)],
          stage_id: @explore
        )
    end
  end

  defp pull_request_file(content),
    do: %{
      filename: "pull-request.json",
      content_type: "application/json",
      binary: Jason.encode!(content)
    }

  # Explore's run ends with `content` pushed, and a member approves Explore's gate: the
  # version is sent and the work item enters Review.
  defp approved!(ctx) do
    work_item = end_run!(ctx.work_item, push_change(ctx.content), @write)
    {:ok, _work_item} = Stages.approve(ctx.scope, work_item, nil, expect_stage: @explore)
    [version] = versions(work_item)
    {reload(work_item), version}
  end

  # A version that a run with the access level `write` at the work item's stage pushes,
  # where the run's process version sends `pull-request` at the end of the run.
  defp pushed_at_stage!(ctx, work_item) do
    deliver!(ctx.version, "end_of_run")
    run = live_stage_run!(work_item)

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
        set: [process_version_id: ctx.version.id]
      )

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
        set: Map.to_list(@write)
      )

    {:ok, version} =
      Artifacts.push({:run, Repo.get!(DispatchRun, run.id)}, reload(work_item), "pull-request", [
        pull_request_file(ctx.content)
      ])

    version
  end

  defp move!(ctx, work_item, stage_id) do
    {:ok, _work_item} =
      Stages.move(ctx.scope, work_item, stage_id, nil, expect_stage: reload(work_item).stage_id)

    reload(work_item)
  end

  defp reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
  defp stored(version), do: Repo.get!(Version, version.id)

  # The change request of `version`.
  defp row(version), do: Repo.get!(Row, stored(version).change_request_id)

  defp versions(work_item) do
    for a <- Artifacts.list(work_item), a.type == "pull-request", v <- a.versions, do: v
  end

  # The change request entries of the adapter's feed, in order.
  defp changes(ctx),
    do: for(%{kind: "change_request"} = entry <- Feed.entries(ctx.adapter), do: entry)

  defp reply!(ctx, version, reply \\ @created) do
    Delivery.delivered(ctx.adapter.id, %{
      change_request_id: version.public_id,
      collection: ctx.content["target"]["collection"],
      reply: reply
    })
  end

  defp failure!(ctx, version) do
    Delivery.failed(ctx.adapter.id, %{
      change_request_id: version.public_id,
      collection: ctx.content["target"]["collection"],
      reason: :unreachable,
      detail: "Try again later. The target returned 503."
    })
  end

  # A second change request of the work item, sent to the adapter and collection of the
  # setup, with an entry in the feed that says `handed_over` true.
  defp other_change_request!(ctx, work_item) do
    artifact = Apiary.DeliveryFixtures.artifact_fixture(work_item, "pull-request", "second")
    version = Apiary.DeliveryFixtures.version_fixture(artifact, 1)
    collection = ctx.content["target"]["collection"]

    row =
      Apiary.DeliveryFixtures.change_request_fixture(work_item,
        adapter_id: ctx.adapter.id,
        collection: collection
      )

    {:ok, seq} =
      Repo.transact(fn ->
        Feed.append(ctx.adapter, %{
          kind: "change_request",
          change_request_id: version.public_id,
          change_kind: "pull-request",
          target: %{"collection" => collection},
          title: "Show the sale price on the receipt",
          text: "",
          handed_over: true,
          data: %{}
        })
      end)

    {1, _rows} =
      Repo.update_all(from(v in Version, where: v.id == ^version.id),
        set: [
          delivery: :sent,
          delivery_adapter_id: ctx.adapter.id,
          delivery_collection_ref: collection,
          delivery_seq: seq,
          delivery_handed_over: true,
          delivery_at: DateTime.utc_now(),
          change_request_id: row.id
        ]
      )

    version
  end

  # The adapter replies to each entry of the version until none waits for a reply.
  defp settle!(ctx, version) do
    if stored(version).delivery == :sent do
      {:ok, :stored} = reply!(ctx, version)
      settle!(ctx, version)
    else
      stored(version)
    end
  end

  # A withdrawal of the version's artifact, its newest version.
  defp withdrawal!(version) do
    row = stored(version)

    Repo.insert!(%Version{
      public_id: Apiary.PublicId.generate(Version.prefix()),
      organisation_id: row.organisation_id,
      workspace_id: row.workspace_id,
      artifact_id: row.artifact_id,
      number: row.number + 1,
      writer: row.writer,
      run_id: row.run_id,
      stage_id: row.stage_id,
      withdrawn: true,
      inserted_at: DateTime.utc_now()
    })
  end

  # The details of the work item's `change_request.hand_over` entries, in order.
  defp handovers(work_item) do
    Repo.all(
      from e in Entry,
        where: e.action == "change_request.hand_over" and e.subject_id == ^work_item.id,
        order_by: [e.inserted_at, e.id],
        select: {e.actor_kind, e.details}
    )
  end

  describe "handed_over?/2" do
    test "is true at the first marked stage and after it, and false before it" do
      document = document(@review)

      assert Processes.handed_over?(document, @explore) == false
      assert Processes.handed_over?(document, @review) == true
      assert Processes.handed_over?(document, @ship) == true
    end

    test "counts the first marked stage, so a later mark changes nothing" do
      document =
        update_in(document(@review), ["stages", Access.at(2)], &Map.put(&1, "hands_over", true))

      assert Processes.handed_over?(document, @review) == true
      assert Processes.handed_over?(document, @explore) == false
    end

    test "is false with no stage, an unknown stage, or no stage marked" do
      assert Processes.handed_over?(document(@review), nil) == false
      assert Processes.handed_over?(document(@review), "st_zzzzzzzzzz") == false
      assert Processes.handed_over?(document(nil), @ship) == false
      assert Processes.hands_over?(%{"hands_over" => "yes"}) == false
    end

    test "is false for a work item with no stage", ctx do
      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_id: nil, stage_state: nil)

      assert Handover.handed_over?(ctx.work_item.id) == false
    end
  end

  describe "the first entry" do
    test "carries true, once, when an approval moves the work item into the marked stage",
         ctx do
      {work_item, version} = approved!(ctx)

      assert work_item.stage_id == @review
      assert [%{data: %{"handed_over" => true} = data}] = changes(ctx)
      assert data["change_request_id"] == version.public_id

      assert %{delivery: :sent, delivery_seq: seq, delivery_handed_over: true} = stored(version)
      assert [%{seq: ^seq}] = changes(ctx)
      assert handovers(work_item) == []

      assert {:ok, :stored} = reply!(ctx, version)
      assert [_first] = changes(ctx)
      assert handovers(work_item) == []
    end

    test "carries true, once, when the approval passes over the next stage into the marked one",
         ctx do
      # Review waits for a type that no run stores, so the runner passes it over.
      document =
        update_in(
          document(@ship),
          ["stages", Access.at(1)],
          &Map.put(&1, "when", %{"input" => "release-notes"})
        )

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^ctx.version.id),
          set: [document: document]
        )

      {work_item, version} = approved!(ctx)

      assert work_item.stage_id == @ship
      assert [%{data: %{"handed_over" => true}}] = changes(ctx)
      assert %{delivery: :sent, delivery_handed_over: true} = stored(version)
      assert handovers(work_item) == []
    end

    test "carries true, once, when the next stage's gate none passes at once into the marked one",
         ctx do
      # Review runs nothing and has the gate none, so it passes on as soon as it is entered.
      document =
        update_in(
          document(@ship),
          ["stages", Access.at(1)],
          &Map.put(&1, "gate", %{"kind" => "none"})
        )

      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^ctx.version.id),
          set: [document: document]
        )

      {work_item, version} = approved!(ctx)

      assert work_item.stage_id == @ship
      assert [%{data: %{"handed_over" => true}}] = changes(ctx)
      assert %{delivery: :sent, delivery_handed_over: true} = stored(version)
      assert handovers(work_item) == []
    end

    test "carries false when an approval moves the work item to a stage before the mark",
         ctx do
      {1, _rows} =
        Repo.update_all(from(v in Processes.Version, where: v.id == ^ctx.version.id),
          set: [document: document(@ship)]
        )

      {work_item, version} = approved!(ctx)

      assert work_item.stage_id == @review
      assert [%{data: %{"handed_over" => false}}] = changes(ctx)
      assert %{delivery: :sent, delivery_handed_over: false} = stored(version)
    end

    test "carries true for a change stored at the marked stage", ctx do
      {work_item, _version} = approved!(ctx)
      version = pushed_at_stage!(ctx, work_item)

      assert [_approved, %{data: %{"handed_over" => true} = data}] = changes(ctx)
      assert data["change_request_id"] == version.public_id
      assert %{delivery: :sent, delivery_handed_over: true} = stored(version)
    end
  end

  # The outcome of the verification (`Apiary.Artifacts.ChangeOutcome`) in a process that
  # hands over at no stage, so only the outcome changes.
  describe "the outcome of the verification" do
    setup ctx do
      version = save!(ctx.scope, document(nil))
      deliver!(version, "after_gate")
      %{version: version}
    end

    # Explore's run pushes the criteria, a verification of `commit` with `overrides`, and
    # what `push` pushes, and a member approves the gate.
    defp verified!(
           ctx,
           work_item,
           commit,
           push \\ push_result(understood_result()),
           overrides \\ %{}
         ) do
      verification = verification_document(Map.put(overrides, "target_version", commit))

      work_item =
        end_run!(
          work_item,
          fn run, registered ->
            push.(run, registered)
            at = Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

            for {type, document} <- [
                  {"acceptance-criteria", criteria_document()},
                  {"verification", verification}
                ] do
              {:ok, _version} =
                Artifacts.push({:run, run}, at, type, [json_file(type, document)],
                  stage_id: @explore
                )
            end
          end,
          @write
        )

      {:ok, _work_item} = Stages.approve(ctx.scope, work_item, nil, expect_stage: @explore)
      reload(work_item)
    end

    defp push_result(result), do: &push_result!(&1, &2, result)

    @first String.duplicate("a1", 20)
    @second String.duplicate("b2", 20)

    # The commit of each entry's outcome, nil for an entry with none.
    defp outcomes(ctx),
      do: for(%{data: data} <- changes(ctx), do: data["verification"]["version"])

    test "is in the first entry where the approval that sends it covers the verification",
         ctx do
      work_item = verified!(ctx, ctx.work_item, @first, push_change(ctx.content))

      assert [%{data: %{"verification" => outcome} = data}] = changes(ctx)

      assert Apiary.Adapters.ChangeRequest.validate(Map.put(data, "kind", "change_request")) ==
               :ok

      assert outcome == ChangeOutcome.current(work_item, WorkItem.target(work_item))
      assert outcome["version"] == @first
    end

    test "is left out where no verification is approved, and nothing is written for it", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      _work_item = move!(ctx, work_item, @ship)

      assert [%{data: data}] = changes(ctx)
      refute Map.has_key?(data, "verification")
    end

    test "is written once, and again when it changed, with no entry in the trail", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      assert outcomes(ctx) == [nil]

      work_item = move!(ctx, work_item, @explore)
      work_item = verified!(ctx, work_item, @first)
      assert outcomes(ctx) == [nil, @first]
      [%{data: first}, %{data: again}] = changes(ctx)

      assert Map.drop(again, ["verification", "previous"]) == Map.delete(first, "previous")
      assert again["previous"] == %{"title" => first["title"], "address" => @created["address"]}

      # The outcome is the same past the next stages, and after a move back there is none.
      {:ok, :stored} = reply!(ctx, version)
      work_item = move!(ctx, work_item, @ship)
      work_item = move!(ctx, work_item, @explore)
      assert outcomes(ctx) == [nil, @first]

      work_item = verified!(ctx, work_item, @second)
      assert outcomes(ctx) == [nil, @first, @second]
      assert handovers(work_item) == []
    end

    # 25 areas with names of 90 characters, more than the contract's 2,000 on a line.
    @areas for n <- 1..25,
               do: %{
                 "area" => String.pad_trailing("area #{n} ", 90, "x"),
                 "files" => ["lib/a.ex"]
               }

    test "is sent with the areas cut to the contract's length, in the first entry", ctx do
      work_item =
        verified!(ctx, ctx.work_item, @first, push_change(ctx.content), %{
          "sensitive_areas" => @areas
        })

      assert [%{data: %{"verification" => %{"look_at" => [line]}}}] = changes(ctx)
      assert String.length(line) == 2000
      assert String.starts_with?(line, "Sensitive areas: area 1 xxx")
      [version] = versions(work_item)
      assert stored(version).delivery == :sent
    end

    test "is sent with the areas cut to the contract's length, in the entry written again",
         ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      work_item = move!(ctx, work_item, @explore)

      verified!(ctx, work_item, @first, push_result(understood_result()), %{
        "sensitive_areas" => @areas
      })

      assert [_first, %{data: %{"verification" => %{"look_at" => [line]}}}] = changes(ctx)
      assert String.length(line) == 2000
      assert stored(version).delivery == :sent

      # The reply finds the outcome it was sent with.
      {:ok, :stored} = reply!(ctx, version)
      assert length(changes(ctx)) == 2
    end

    test "waits for the reply to the entry before it", ctx do
      {work_item, version} = approved!(ctx)
      work_item = move!(ctx, work_item, @explore)
      verified!(ctx, work_item, @first)
      assert outcomes(ctx) == [nil]

      {:ok, :stored} = reply!(ctx, version)
      assert outcomes(ctx) == [nil, @first]
    end

    test "is in the entry sent again after a failure, also once a move back ended the approval",
         ctx do
      work_item = verified!(ctx, ctx.work_item, @first, push_change(ctx.content))
      [version] = versions(work_item)
      {:ok, :stored} = failure!(ctx, version)
      _work_item = move!(ctx, work_item, @explore)
      assert outcomes(ctx) == [@first]

      {:ok, 1} =
        Repo.transact(fn ->
          {:ok,
           Handover.resend(work_item.id, ctx.adapter.id, ctx.content["target"]["collection"])}
        end)

      assert [%{data: %{"verification" => sent}}, %{data: %{"verification" => sent}}] =
               changes(ctx)
    end

    test "is not in the entry of a new version made after a move back, until the next approval",
         ctx do
      work_item = verified!(ctx, ctx.work_item, @first, push_change(ctx.content))
      [version] = versions(work_item)
      {:ok, :stored} = reply!(ctx, version)

      work_item = move!(ctx, work_item, @explore)
      next = pushed_at_stage!(ctx, work_item)
      assert outcomes(ctx) == [@first, nil]
      {:ok, :stored} = reply!(ctx, next)

      work_item = reload(work_item)
      verified!(ctx, work_item, @second)
      assert outcomes(ctx) == [@first, nil, @second]
      assert List.last(changes(ctx)).data["change_request_id"] == next.public_id
    end

    test "is written at a reopen where it changed while the change request was closed", ctx do
      work_item = verified!(ctx, ctx.work_item, @first, push_change(ctx.content))
      [version] = versions(work_item)
      {:ok, :stored} = reply!(ctx, version)
      {:ok, closed} = ChangeRequests.finish(row(version), :closed, DateTime.utc_now())

      work_item = move!(ctx, work_item, @explore)
      verified!(ctx, work_item, @second)
      assert outcomes(ctx) == [@first]

      {:ok, _row} = ChangeRequests.reopen(closed)
      assert outcomes(ctx) == [@first, @second]
    end
  end

  describe "the entry written again" do
    test "follows the reply when the work item moved back while it waited", ctx do
      {work_item, version} = approved!(ctx)
      work_item = move!(ctx, work_item, @explore)
      assert [_first] = changes(ctx)

      assert reply!(ctx, version) == {:ok, :stored}

      assert [%{seq: first_seq, data: first}, %{seq: seq, data: copy}] = changes(ctx)
      assert seq > first_seq
      assert copy["handed_over"] == false
      assert copy["must_understand"] == ["/handed_over"]
      assert first["must_understand"] == ["/handed_over"]

      assert Map.drop(copy, ["handed_over", "previous"]) ==
               Map.drop(first, ["handed_over", "previous"])

      assert copy["previous"] == %{"title" => first["title"], "address" => @created["address"]}

      assert %{
               delivery: :sent,
               delivery_seq: ^seq,
               delivery_handed_over: false,
               delivery_reply: @created
             } = stored(version)

      assert handovers(work_item) == [
               {:instance, %{"handed_over" => false, "change_request_id" => version.public_id}}
             ]
    end

    test "is written false after a move back, and true is kept past the marked stage", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)

      # Past the marked stage the work item is still handed over: nothing is written.
      work_item = move!(ctx, work_item, @ship)
      assert length(changes(ctx)) == 1

      work_item = move!(ctx, work_item, @explore)
      assert [_first, %{data: %{"handed_over" => false}}] = changes(ctx)

      # A reply with no address keeps the address of the reply before it, and the next
      # entry written again names it.
      {:ok, :stored} = reply!(ctx, version, %{"action" => "updated"})
      assert stored(version).delivery_reply["address"] == @created["address"]

      _work_item = move!(ctx, work_item, @review)
      assert [_first, _false, %{data: %{"handed_over" => true} = copy}] = changes(ctx)
      assert copy["previous"]["address"] == @created["address"]

      assert [{:instance, %{"handed_over" => false}}, {:instance, %{"handed_over" => true}}] =
               handovers(work_item)
    end

    test "is not written when the fact is back to what the entry said before the reply",
         ctx do
      {work_item, version} = approved!(ctx)
      work_item = move!(ctx, work_item, @explore)
      _work_item = move!(ctx, work_item, @ship)

      assert {:ok, :stored} = reply!(ctx, version)
      assert [_first] = changes(ctx)
      assert stored(version).delivery == :delivered
      assert handovers(work_item) == []
    end

    test "is written once, with the newest fact, when the fact changes twice while it waits",
         ctx do
      {work_item, version} = approved!(ctx)
      work_item = move!(ctx, work_item, @explore)
      work_item = move!(ctx, work_item, @ship)
      _work_item = move!(ctx, work_item, @explore)

      assert {:ok, :stored} = failure!(ctx, version)
      assert [_first, %{data: %{"handed_over" => false} = copy}] = changes(ctx)
      refute Map.has_key?(copy["previous"], "address")

      assert %{delivery: :sent, delivery_failure: nil, delivery_detail: nil} = stored(version)
    end

    test "names the address the adapter reported for an earlier version", ctx do
      {work_item, version} = approved!(ctx)
      settle!(ctx, version)
      work_item = move!(ctx, work_item, @explore)

      next = pushed_at_stage!(ctx, work_item)
      assert %{data: sent} = List.last(changes(ctx))
      assert sent["change_request_id"] == next.public_id
      assert sent["previous"]["address"] == @created["address"]
      assert {:ok, :stored} = failure!(ctx, next)

      _work_item = move!(ctx, work_item, @review)

      assert %{data: copy} = List.last(changes(ctx))
      assert copy["change_request_id"] == next.public_id
      assert copy["handed_over"] == true
      assert copy["previous"]["address"] == @created["address"]
    end

    test "takes the reply or the failure report of the entry written again", ctx do
      {work_item, version} = approved!(ctx)
      _work_item = move!(ctx, work_item, @explore)
      {:ok, :stored} = reply!(ctx, version)
      assert [_first, _false] = changes(ctx)

      assert {:ok, :stored} = failure!(ctx, version)
      assert %{delivery: :failed, delivery_failure: :unreachable} = row = stored(version)
      assert row.delivery_reply == @created

      # A reply for an entry that already has its failure report changes nothing.
      assert reply!(ctx, version) == {:ok, :ignored}
    end

    test "is written when a save of the process moves the mark", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      assert [%{data: %{"handed_over" => true}}] = changes(ctx)

      save!(ctx.scope, document(@ship))
      assert reload(work_item).stage_id == @review
      assert [_first, %{data: %{"handed_over" => false}}] = changes(ctx)

      {:ok, :stored} = reply!(ctx, version)
      save!(ctx.scope, document(@review))
      assert [_first, _false, %{data: %{"handed_over" => true}}] = changes(ctx)
    end

    test "is not written for a change that was never sent", ctx do
      work_item = end_run!(ctx.work_item, push_change(ctx.content), @write)
      [version] = versions(work_item)
      assert stored(version).delivery == nil

      {:ok, _work_item} = Stages.move(ctx.scope, work_item, @review, nil, expect_stage: @explore)
      assert changes(ctx) == []
      assert handovers(work_item) == []
    end

    test "in the update that stores the adapter's failure report, a write again that fails the contract's check replaces it",
         ctx do
      {work_item, version} = approved!(ctx)
      _work_item = move!(ctx, work_item, @explore)
      assert %{delivery: :sent} = stored(version)

      # A stored address that the contract's check refuses, as `previous.address`.
      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [delivery_reply: %{"address" => %{"url" => 7}}]
        )

      assert {:ok, :stored} = failure!(ctx, version)

      assert length(changes(ctx)) == 1

      assert %{delivery: :failed, delivery_failure: :invalid, delivery_detail: detail} =
               stored(version)

      assert detail =~ "#/previous"
    end

    test "in the update that stores the adapter's failure report, another change request still records target_removed",
         ctx do
      {work_item, version} = approved!(ctx)

      # A second change request of the work item, sent to the same adapter and collection,
      # whose entry also says true.
      other = other_change_request!(ctx, work_item)

      _work_item = move!(ctx, work_item, @explore)
      assert %{delivery: :sent} = stored(version)
      assert %{delivery: :sent} = stored(other)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )

      # The second one's reply came while the first waited.
      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^other.id),
          set: [delivery: :delivered]
        )

      assert {:ok, :stored} = failure!(ctx, version)

      assert %{delivery: :failed, delivery_failure: :unreachable} = stored(version)
      assert %{delivery: :failed, delivery_failure: :target_removed} = stored(other)
      assert length(changes(ctx)) == 2
    end

    test "a later write again that fails replaces the adapter's failure reason", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = failure!(ctx, version)

      assert %{delivery: :failed, delivery_failure: :unreachable, delivery_at: at} =
               stored(version)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )

      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert length(changes(ctx)) == 1

      assert %{
               delivery: :failed,
               delivery_failure: :target_removed,
               delivery_detail: nil,
               delivery_at: later
             } = stored(version)

      assert DateTime.compare(later, at) == :gt
      assert handovers(work_item) == []
    end

    test "a later write again that fails the contract's check replaces target_removed",
         ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )

      work_item = move!(ctx, work_item, @explore)

      assert %{delivery: :failed, delivery_failure: :target_removed, delivery_at: at} =
               stored(version)

      # The collection is live again, and a stored address that the contract's check
      # refuses goes into `previous.address`.
      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: nil, ended_reason: nil]
        )

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [delivery_reply: %{"address" => %{"url" => 7}}]
        )

      # Review says what the entry said, so only the move back to Explore writes again.
      work_item = move!(ctx, work_item, @review)
      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert length(changes(ctx)) == 1

      assert %{delivery: :failed, delivery_failure: :invalid, delivery_detail: detail} =
               row = stored(version)

      assert detail =~ "#/previous"
      assert DateTime.compare(row.delivery_at, at) == :gt
      assert handovers(work_item) == []
    end

    test "records target_removed and keeps the move when the adapter's collection ended",
         ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      before = changes(ctx)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )

      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert changes(ctx) == before
      assert %{delivery: :failed, delivery_failure: :target_removed} = stored(version)
      assert handovers(work_item) == []
    end

    test "records target_removed and keeps the move when the workspace's target row is gone",
         ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      before = changes(ctx)

      {1, _rows} = Repo.delete_all(from(t in Target, where: t.id == ^ctx.target_id))

      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert changes(ctx) == before
      assert %{delivery: :failed, delivery_failure: :target_removed} = stored(version)
      assert handovers(work_item) == []
    end

    test "records target_removed and keeps the move when the adapter's row is gone", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      before = changes(ctx)

      # As the deletion of the adapter's row leaves the version (`ON DELETE SET NULL`).
      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [delivery_adapter_id: nil]
        )

      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert changes(ctx) == before
      assert %{delivery: :failed, delivery_failure: :target_removed} = stored(version)
      assert handovers(work_item) == []
    end

    test "records invalid and keeps the move when the entry fails the contract's check", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)

      # A stored address that the contract's check refuses, as `previous.address`.
      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [delivery_reply: %{"address" => %{"url" => 7}}]
        )

      before = handovers(work_item)
      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert length(changes(ctx)) == 1
      assert handovers(work_item) == before

      assert %{delivery: :failed, delivery_failure: :invalid, delivery_detail: detail} =
               stored(version)

      assert detail =~ "#/previous"
    end

    test "is not written, and nothing fails, when the adapter no longer lists the kind", ctx do
      {work_item, version} = approved!(ctx)
      row = settle!(ctx, version)
      before = {changes(ctx), handovers(work_item)}

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^ctx.adapter.id),
          set: [change_kinds: ["issue"]]
        )

      work_item = move!(ctx, work_item, @explore)

      assert work_item.stage_id == @explore
      assert {changes(ctx), handovers(work_item)} == before
      assert stored(version) == row
    end

    test "leaves a version sent before the entry's number was kept", ctx do
      {work_item, version} = approved!(ctx)
      work_item = move!(ctx, work_item, @explore)

      # Its entry said false, and the marked stage makes the fact true.
      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [delivery: :delivered, delivery_seq: nil, delivery_handed_over: false]
        )

      _work_item = move!(ctx, work_item, @review)
      assert length(changes(ctx)) == 1
      assert handovers(work_item) == []
    end
  end

  describe "the entry of a change request that was accepted or closed" do
    for state <- [:accepted, :closed] do
      test "is not written again after #{state}", ctx do
        {work_item, version} = approved!(ctx)
        settle!(ctx, version)
        {:ok, _row} = ChangeRequests.finish(row(version), unquote(state), DateTime.utc_now())

        work_item = move!(ctx, work_item, @explore)

        assert [_first] = changes(ctx)
        assert %{delivery: :delivered, delivery_handed_over: true} = stored(version)
        assert handovers(work_item) == []
      end
    end

    test "is written again at a reopen, with the fact the work item has by then", ctx do
      {work_item, version} = approved!(ctx)
      settle!(ctx, version)
      {:ok, closed} = ChangeRequests.finish(row(version), :closed, DateTime.utc_now())

      work_item = move!(ctx, work_item, @explore)
      assert [_first] = changes(ctx)

      assert {:ok, %Row{state: :open, ended_at: nil}} = ChangeRequests.reopen(closed)

      assert [%{data: first}, %{data: copy}] = changes(ctx)
      assert copy["change_request_id"] == version.public_id
      assert copy["handed_over"] == false
      assert copy["previous"] == %{"title" => first["title"], "address" => @created["address"]}
      assert %{delivery: :sent, delivery_handed_over: false} = stored(version)

      assert handovers(work_item) == [
               {:instance, %{"handed_over" => false, "change_request_id" => version.public_id}}
             ]
    end

    test "is written again when the adapter reports that the close ended", ctx do
      {work_item, version} = approved!(ctx)
      settle!(ctx, version)
      %Row{adapter_id: adapter_id, collection: collection} = row(version)

      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^adapter_id),
          set: [event_kinds: [%{"kind" => "change.closed", "label" => "When it is closed"}]]
        )

      # The scope of a request under a key of the adapter (`Apiary.Facts.report/2`, which
      # `POST /v1/work-item-events` calls).
      adapter = Repo.get!(Node, adapter_id)

      key_scope = %Apiary.Accounts.Scope{
        access_key: %Apiary.AccessKeys.AccessKey{
          node_id: adapter_id,
          organisation_id: nil,
          workspace_id: nil,
          node: adapter
        }
      }

      event = fn state, time ->
        %{
          time: time,
          kind: "change.closed",
          key: "3e2d1c0b9a8f",
          state: state,
          summary: "The change request was closed.",
          subject: {:change_request, version.public_id, collection},
          comment: nil,
          url: nil
        }
      end

      assert {:ok, :accepted} =
               Apiary.Facts.report(key_scope, event.(:open, ~U[2026-12-01 09:30:00.000000Z]))

      assert %Row{state: :closed} = row(version)
      move!(ctx, work_item, @explore)
      assert [_first] = changes(ctx)

      assert {:ok, :accepted} =
               Apiary.Facts.report(key_scope, event.(:cleared, ~U[2026-12-01 09:31:00.000000Z]))

      assert %Row{state: :open, ended_at: nil} = row(version)
      assert [_first, %{data: copy}] = changes(ctx)
      assert copy["change_request_id"] == version.public_id
      assert copy["handed_over"] == false
      assert %{delivery: :sent, delivery_handed_over: false} = stored(version)
    end

    test "is not written at a reopen when the fact is what the entry said", ctx do
      {work_item, version} = approved!(ctx)
      settle!(ctx, version)
      {:ok, closed} = ChangeRequests.finish(row(version), :closed, DateTime.utc_now())

      assert {:ok, %Row{state: :open}} = ChangeRequests.reopen(closed)

      assert [_first] = changes(ctx)
      assert stored(version).delivery == :delivered
      assert handovers(work_item) == []
    end

    test "is not written again for a version with no change request", ctx do
      {work_item, version} = approved!(ctx)
      settle!(ctx, version)

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [change_request_id: nil]
        )

      work_item = move!(ctx, work_item, @explore)

      assert [_first] = changes(ctx)
      assert %{delivery: :delivered, delivery_handed_over: true} = stored(version)
      assert handovers(work_item) == []
    end

    test "is written per change request: the newest version of each open one", ctx do
      {work_item, first} = approved!(ctx)
      settle!(ctx, first)
      {:ok, closed} = ChangeRequests.finish(row(first), :closed, DateTime.utc_now())
      work_item = move!(ctx, work_item, @explore)

      # The next version of the artifact opens another change request.
      second = pushed_at_stage!(ctx, work_item)
      assert row(second).id != closed.id
      assert %{data: sent} = List.last(changes(ctx))
      assert sent["handed_over"] == false
      refute Map.has_key?(sent, "previous")
      settle!(ctx, second)
      assert length(changes(ctx)) == 2

      # Open again, the first change request gets the fact it missed. The second already
      # says it.
      {:ok, _row} = ChangeRequests.reopen(closed)
      assert [_first, _second, %{data: copy}] = changes(ctx)
      assert {copy["change_request_id"], copy["handed_over"]} == {first.public_id, false}
      settle!(ctx, first)

      _work_item = move!(ctx, work_item, @review)

      assert [_first, _second, _copy, %{data: one}, %{data: other}] = changes(ctx)
      assert one["handed_over"] and other["handed_over"]

      assert Enum.sort([one["change_request_id"], other["change_request_id"]]) ==
               Enum.sort([first.public_id, second.public_id])
    end
  end

  describe "the entry not written again" do
    test "where the change request is that the work item was taken in from", ctx do
      {work_item, version} = approved!(ctx)
      settle!(ctx, version)

      source =
        Apiary.DeliveryFixtures.seen_change_request_fixture(work_item.organisation_id,
          adapter_id: ctx.adapter.id,
          collection: ctx.content["target"]["collection"]
        )

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [source_change_request_id: source.id, item_id: nil, external_ref: nil]
        )

      _work_item = move!(ctx, reload(work_item), @explore)
      assert length(changes(ctx)) == 1
      assert stored(version).delivery == :delivered
      assert handovers(work_item) == []
    end

    test "for an artifact whose newest version is a withdrawal", ctx do
      {work_item, version} = approved!(ctx)
      assert %{delivery: :delivered, delivery_handed_over: true} = settle!(ctx, version)
      before = changes(ctx)
      withdrawal!(version)

      _work_item = move!(ctx, work_item, @explore)
      assert changes(ctx) == before
      assert %{delivery: :delivered, delivery_handed_over: true} = stored(version)
    end
  end

  # The adapter's failure report for the version's newest entry, for `reason`.
  defp failed!(ctx, version, reason) do
    Delivery.failed(ctx.adapter.id, %{
      change_request_id: version.public_id,
      collection: ctx.content["target"]["collection"],
      reason: reason,
      detail: "Open the pull request again. The target returned 422."
    })
  end

  defp resend!(ctx), do: Delivery.resend(ctx.adapter.id, ctx.content["target"]["collection"])

  # The first failure report came `hours` before now.
  defp failed_hours_ago!(version, hours) do
    at = DateTime.add(DateTime.utc_now(), -hours * 3600, :second)

    {1, _rows} =
      Repo.update_all(from(v in Version, where: v.id == ^version.id),
        set: [delivery_failed_at: at]
      )
  end

  # A failure report stored before `delivery_failed_at` existed, `hours` before now: the
  # column is nil and `delivery_at` is the report's time.
  defp failed_before_the_column!(version, hours) do
    at = DateTime.add(DateTime.utc_now(), -hours * 3600, :second)

    {1, _rows} =
      Repo.update_all(from(v in Version, where: v.id == ^version.id),
        set: [delivery_failed_at: nil, delivery_at: at]
      )
  end

  describe "the delivery sent again on the adapter's periodic check" do
    test "sends again a failure stored before the first failure's time was kept, from then",
         ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)
      failed_before_the_column!(version, 2)

      assert %{delivery: :failed, delivery_failure: :refused, delivery_failed_at: nil} =
               failed = stored(version)

      first = failed.delivery_at
      assert Delivery.resend_due?(failed, DateTime.utc_now())
      assert Delivery.standing(failed, DateTime.utc_now()) == :trying

      assert :ok = resend!(ctx)
      assert [_sent, %{seq: seq}] = changes(ctx)

      assert %{delivery: :sent, delivery_seq: ^seq, delivery_failed_at: ^first} =
               stored(version)

      assert Delivery.standing(stored(version), DateTime.utc_now()) == :trying

      assert {:ok, :stored} = failed!(ctx, version, :unreachable)

      assert %{delivery: :failed, delivery_failure: :unreachable, delivery_failed_at: ^first} =
               stored(version)
    end

    test "sends nothing for a failure stored before the first failure's time was kept, 24 hours on",
         ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)
      failed_before_the_column!(version, 25)

      refute Delivery.resend_due?(stored(version), DateTime.utc_now())
      assert Delivery.standing(stored(version), DateTime.utc_now()) == :not_delivered

      assert :ok = resend!(ctx)
      assert [_first] = changes(ctx)

      assert %{delivery: :failed, delivery_failure: :refused, delivery_failed_at: nil} =
               stored(version)
    end

    test "sends a refused pull request again, with today's fact, until a reply clears it",
         ctx do
      {work_item, version} = approved!(ctx)
      assert {:ok, :stored} = failed!(ctx, version, :refused)

      assert %{delivery: :failed, delivery_failure: :refused, delivery_failed_at: first} =
               stored(version)

      assert %DateTime{} = first
      assert Delivery.standing(stored(version), DateTime.utc_now()) == :trying

      assert :ok = resend!(ctx)

      assert [%{data: sent}, %{seq: seq, data: again}] = changes(ctx)
      assert again["change_request_id"] == version.public_id
      assert again["handed_over"] == true
      assert again["previous"] == %{"title" => sent["title"]}

      assert Map.drop(again, ["previous"]) == Map.drop(sent, ["previous"])

      assert %{
               delivery: :sent,
               delivery_seq: ^seq,
               delivery_failure: nil,
               delivery_detail: nil,
               delivery_failed_at: ^first
             } = stored(version)

      assert Delivery.standing(stored(version), DateTime.utc_now()) == :trying
      assert handovers(work_item) == []

      # A check while the entry waits for its reply sends nothing.
      assert :ok = resend!(ctx)
      assert length(changes(ctx)) == 2

      assert {:ok, :stored} = reply!(ctx, version)

      assert %{delivery: :delivered, delivery_failure: nil, delivery_failed_at: nil} =
               stored(version)

      assert Delivery.standing(stored(version), DateTime.utc_now()) == nil
    end

    test "keeps the first failure's time through a second failure", ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :unreachable)
      failed_hours_ago!(version, 2)
      first = stored(version).delivery_failed_at

      :ok = resend!(ctx)
      assert {:ok, :stored} = failed!(ctx, version, :refused)

      assert %{delivery: :failed, delivery_failure: :refused, delivery_failed_at: ^first} =
               stored(version)
    end

    test "sends nothing 24 hours after the first failure, and the version is not delivered",
         ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)

      failed_hours_ago!(version, 23)
      assert Delivery.resend_due?(stored(version), DateTime.utc_now())

      failed_hours_ago!(version, 24)
      refute Delivery.resend_due?(stored(version), DateTime.utc_now())

      assert :ok = resend!(ctx)
      assert [_first] = changes(ctx)
      assert %{delivery: :failed, delivery_failure: :refused} = stored(version)
      assert Delivery.standing(stored(version), DateTime.utc_now()) == :not_delivered
    end

    test "sends a not permitted entry again for 24 hours from the first failure", ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :not_permitted)

      failed_hours_ago!(version, 23)
      assert Delivery.resend_due?(stored(version), DateTime.utc_now())
      assert Delivery.standing(stored(version), DateTime.utc_now()) == :trying

      failed_hours_ago!(version, 24)
      refute Delivery.resend_due?(stored(version), DateTime.utc_now())
      assert :ok = resend!(ctx)
      assert [_first] = changes(ctx)
      assert Delivery.standing(stored(version), DateTime.utc_now()) == :not_delivered
    end

    test "sends a failed handover again with today's fact, in the first failure's 24 hours",
         ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      work_item = move!(ctx, work_item, @explore)
      {:ok, :stored} = reply!(ctx, version)
      work_item = move!(ctx, work_item, @review)
      assert [_sent, _false, %{data: %{"handed_over" => true} = handover}] = changes(ctx)
      written = handovers(work_item)

      # The handover fails, and the next change of the stage leaves it: the entry said true.
      assert {:ok, :stored} = failed!(ctx, version, :not_permitted)
      assert %{delivery: :failed, delivery_handed_over: true} = stored(version)
      failed_hours_ago!(version, 2)
      first = stored(version).delivery_failed_at

      assert :ok = resend!(ctx)
      assert [_sent, _false, _true, %{seq: seq, data: again}] = changes(ctx)
      assert again["handed_over"] == true
      assert Map.drop(again, ["previous"]) == Map.drop(handover, ["previous"])

      assert %{
               delivery: :sent,
               delivery_seq: ^seq,
               delivery_handed_over: true,
               delivery_failure: nil,
               delivery_detail: nil,
               delivery_failed_at: ^first
             } = stored(version)

      assert handovers(work_item) == written

      # A second failure keeps the first one's time: the 24 hours run from it.
      assert {:ok, :stored} = failed!(ctx, version, :not_permitted)
      assert %{delivery: :failed, delivery_failed_at: ^first} = stored(version)
      assert :ok = resend!(ctx)
      assert [_sent, _false, _true, _again, _third] = changes(ctx)
      assert {:ok, :stored} = reply!(ctx, version)

      assert %{delivery: :delivered, delivery_failure: nil, delivery_failed_at: nil} =
               stored(version)
    end

    for reason <- [:too_long, :target_gone] do
      test "sends nothing for the reason #{reason}", ctx do
        {_work_item, version} = approved!(ctx)
        {:ok, :stored} = failed!(ctx, version, unquote(reason))

        assert :ok = resend!(ctx)
        assert [_first] = changes(ctx)
        assert %{delivery: :failed, delivery_failure: unquote(reason)} = stored(version)
        assert Delivery.standing(stored(version), DateTime.utc_now()) == :not_delivered
      end
    end

    test "sends nothing for a version that failed Qory Apiary's check", ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)

      {1, _rows} =
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [delivery_failure: :invalid]
        )

      assert :ok = resend!(ctx)
      assert [_first] = changes(ctx)
      assert Delivery.standing(stored(version), DateTime.utc_now()) == :not_delivered
    end

    test "sends nothing to another collection or adapter", ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)

      assert :ok = Delivery.resend(ctx.adapter.id, "example/other")
      assert :ok = Delivery.resend(Ecto.UUID.generate(), ctx.content["target"]["collection"])
      assert [_first] = changes(ctx)
    end

    test "sends nothing for a kind the adapter does not list, which Qory Apiary never sent",
         ctx do
      {1, _rows} =
        Repo.update_all(from(n in Node, where: n.id == ^ctx.adapter.id),
          set: [change_kinds: ["reply"]]
        )

      {_work_item, version} = approved!(ctx)
      assert %{delivery: nil, delivery_failed_at: nil} = stored(version)

      assert :ok = resend!(ctx)
      assert changes(ctx) == []
      assert stored(version).delivery == nil
    end

    test "records target_removed when the adapter's collection ended", ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: DateTime.utc_now(), ended_reason: :disconnected]
        )

      assert :ok = resend!(ctx)
      assert [_first] = changes(ctx)
      assert %{delivery: :failed, delivery_failure: :target_removed} = stored(version)
    end

    test "the first part of a listing of the collection's changes seen sends it again", ctx do
      {_work_item, version} = approved!(ctx)
      {:ok, :stored} = failed!(ctx, version, :refused)

      ref = ctx.content["target"]["collection"]
      started_at = DateTime.truncate(DateTime.utc_now(), :second)

      key_scope = %Apiary.Accounts.Scope{
        access_key: %Apiary.AccessKeys.AccessKey{node_id: ctx.adapter.id, node: ctx.adapter}
      }

      report = fn listing ->
        %{time: started_at, collection_ref: ref, changes: [], listing: listing}
      end

      part = fn id, part ->
        %{id: id, part: part, started_at: started_at, complete: false}
      end

      # A report that is no listing, and a later part, send nothing.
      assert {:ok, :accepted} = Apiary.ChangeRequests.Seen.post(key_scope, report.(nil))
      assert [_first] = changes(ctx)

      assert {:ok, :accepted} =
               Apiary.ChangeRequests.Seen.post(key_scope, report.(part.("check-1", 1)))

      assert [_first, %{data: %{"change_request_id" => id}}] = changes(ctx)
      assert id == version.public_id
      assert stored(version).delivery == :sent

      {:ok, :stored} = failed!(ctx, version, :refused)

      assert {:ok, :accepted} =
               Apiary.ChangeRequests.Seen.post(key_scope, report.(part.("check-1", 2)))

      assert [_first, _again] = changes(ctx)
    end
  end

  # The work item's ticket and the connection it came through, as a take in again needs.
  defp ticket(work_item), do: Repo.get!(Apiary.Sources.Item, work_item.item_id)

  defp connection(ctx), do: Repo.get!(Apiary.Adapters.Connection, ctx.collection.connection_id)

  # The work item, closed, taken in again in a new workspace of the organisation.
  defp moved!(ctx, work_item) do
    there =
      workspace_scope(ctx.scope.user, workspace_fixture(ctx.scope.organisation, "Other site"))

    %{work_item: moved} =
      moved_work_item_fixture(ctx.scope, work_item, ticket(work_item), connection(ctx), there)

    moved = reload(moved)
    assert moved.workspace_id == there.workspace.id
    moved
  end

  # The work item, closed, taken in again in its workspace: it enters Explore again.
  defp taken_in_again!(ctx, work_item) do
    {:ok, _closed} = Apiary.WorkItems.close(ctx.scope, reload(work_item))
    {:ok, again} = Apiary.WorkItems.take_in_again(ctx.scope, ticket(work_item).public_id)
    again = reload(again)
    assert again.stage_id == @explore
    again
  end

  describe "the entry written again after a take in again" do
    # The version keeps the adapter and the collection it went to, and the other workspace
    # has no collection of them assigned.
    test "into another workspace records target_removed when that workspace has no collection of the change request, and the take in again stands",
         ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)

      moved = moved!(ctx, work_item)

      assert moved.state == :exploring
      assert length(changes(ctx)) == 1

      assert %{
               delivery: :failed,
               delivery_failure: :target_removed,
               delivery_handed_over: true,
               delivery_adapter_id: adapter_id,
               delivery_collection_ref: collection
             } = stored(version)

      assert {adapter_id, collection} == {ctx.adapter.id, ctx.content["target"]["collection"]}

      assert handovers(moved) == []
    end

    # The entry waits for its reply during the move. The reply is stored, with no failure,
    # and the entry written again then fails in the other workspace.
    test "into another workspace stores the reply to the entry, then records target_removed",
         ctx do
      {work_item, version} = approved!(ctx)
      moved = moved!(ctx, work_item)
      assert %{delivery: :sent, delivery_failure: nil} = stored(version)

      assert {:ok, :stored} = reply!(ctx, version)

      assert length(changes(ctx)) == 1

      assert %{
               delivery: :failed,
               delivery_failure: :target_removed,
               delivery_reply: @created
             } = stored(version)

      assert handovers(moved) == []
    end

    # The same move, with the adapter's failure report in place of a reply. A failure sets
    # the reason, the detail and the time together, so a kept reason and detail show the
    # report was left as it is.
    test "into another workspace keeps the adapter's failure reason when the entry written again finds the target gone",
         ctx do
      {work_item, version} = approved!(ctx)
      moved = moved!(ctx, work_item)
      assert %{delivery: :sent, delivery_seq: seq} = stored(version)

      assert {:ok, :stored} = failure!(ctx, version)

      assert length(changes(ctx)) == 1

      assert %{
               delivery: :failed,
               delivery_failure: :unreachable,
               delivery_detail: "Try again later. The target returned 503.",
               delivery_seq: ^seq,
               delivery_handed_over: true
             } = stored(version)

      assert handovers(moved) == []
    end

    test "in the same workspace says false at Explore, and an undo puts back true", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)

      again = taken_in_again!(ctx, work_item)

      assert [_first, %{data: %{"handed_over" => false}}] = changes(ctx)
      assert %{delivery: :sent, delivery_handed_over: false} = stored(version)

      # The reply to the false entry writes nothing: the fact is still false.
      {:ok, :stored} = reply!(ctx, version)
      assert length(changes(ctx)) == 2

      {:ok, back} = Apiary.WorkItems.undo(ctx.scope, again)
      assert reload(back).stage_id == @review

      assert [_first, _false, %{data: %{"handed_over" => true} = copy}] = changes(ctx)
      assert copy["previous"]["address"] == @created["address"]
      assert %{delivery: :sent, delivery_handed_over: true} = stored(version)

      assert [
               {:instance, %{"handed_over" => false}},
               {:instance, %{"handed_over" => true}}
             ] = handovers(back)
    end

    test "and its undo write nothing where the stage put back says what the entry said",
         ctx do
      {work_item, version} = approved!(ctx)
      work_item = move!(ctx, work_item, @explore)
      assert %{delivery: :delivered, delivery_handed_over: false} = settle!(ctx, version)
      before = {changes(ctx), handovers(work_item)}

      again = taken_in_again!(ctx, work_item)
      {:ok, back} = Apiary.WorkItems.undo(ctx.scope, again)

      assert reload(back).stage_id == @explore
      assert {changes(ctx), handovers(back)} == before
      assert %{delivery: :delivered, delivery_handed_over: false} = stored(version)
    end

    test "an undo records target_removed when the collection ended, and the undo stands", ctx do
      {work_item, version} = approved!(ctx)
      {:ok, :stored} = reply!(ctx, version)
      again = taken_in_again!(ctx, work_item)
      {:ok, :stored} = reply!(ctx, version)

      {1, _rows} =
        Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
          set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
        )

      {:ok, back} = Apiary.WorkItems.undo(ctx.scope, again)

      assert reload(back).stage_id == @review
      assert length(changes(ctx)) == 2
      assert %{delivery: :failed, delivery_failure: :target_removed} = stored(version)
    end
  end
end

defmodule Apiary.Stages.SettledTargetsTest do
  # A work item with no target gets one before a run of a stage after Explore is queued
  # (`Apiary.WorkItems.WorkItemTarget.settled/2`): the targets of its proposal's
  # `targets.json`, or, where the proposal has no such file, its ticket's.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.Collection
  alias Apiary.{Artifacts, Dispatches, Processes, Repo, Stages, WorkItems}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Run, Target}
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"

  @body ~s({"version":3,"time":"2026-10-18T12:00:00Z"})

  @apply [
    %{
      "hosts" => ["forge.example.com"],
      "scheme" => "basic",
      "username" => "token-user",
      "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
    }
  ]

  # A work item whose Explore runs, taken in from a ticket of a destination, `shop`; `docs`
  # is another destination of the workspace. A test tagged `gate: "none"` has that gate at
  # Explore, one tagged `domain:` a workspace of that domain.
  setup ctx do
    %{scope: scope} = sign_up_fixture()
    scope = if ctx[:domain], do: with_domain(scope, ctx[:domain]), else: scope
    place = handover_place_fixture(scope, allow_secrets: true)
    save!(scope, ctx[:gate] || "person")

    connection = ticket_connection_fixture(scope)
    shop = destination_fixture(scope, %{path: "acme/shop", connection: connection})
    docs = destination_fixture(scope, %{path: "acme/docs"})
    Repo.update_all(from(n in Node, where: n.targets), set: [source_apply: @apply])

    collection = Repo.get_by!(Collection, external_ref: shop.collection_external_ref)
    ticket = source_item_fixture(scope, collection: collection)
    {:ok, taken_in} = WorkItems.take_in(scope, ticket.public_id)
    work_item = reload(taken_in)
    assert WorkItemTarget.targets(work_item) == []

    Map.merge(place, %{
      scope: scope,
      work_item: work_item,
      ticket: ticket,
      collection: collection,
      shop: shop,
      docs: docs
    })
  end

  defp save!(scope, gate) do
    person = %{"kind" => "person", "approvers" => "members"}
    first = if gate == "none", do: %{"kind" => "none"}, else: person

    stage = fn id, name, workflow, gate, outputs ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => [%{"workflow" => workflow}],
        "outputs" => outputs,
        "gate" => gate
      }
    end

    {:ok, _version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage.(@explore, "Explore", "explore-a-ticket", first, [
            %{"type" => "proposal", "required" => true}
          ]),
          stage.(@build, "Build", "implement-changes", person, [])
        ]
      })
  end

  defp reload(%WorkItem{id: id}), do: Stages.at_row(Repo.get!(WorkItem, id))

  # The end of an Explore run that pushes a proposal, whose `targets.json` lists `targets`.
  defp proposal(targets) do
    fn run, registered ->
      destinations = for target <- targets, do: %{"id" => target.public_id}
      documents = Jason.encode!(%{"inputs" => %{"destinations" => destinations}})

      Repo.update_all(from(r in Run, where: r.id == ^registered.id),
        set: [run_documents: documents]
      )

      listed = for target <- targets, do: %{"id" => target.public_id, "why" => "It is there."}

      files = [
        %{filename: "proposal.md", content_type: "text/markdown", binary: "# Prices\n\nText.\n"},
        %{
          filename: "targets.json",
          content_type: "application/json",
          binary: Jason.encode!(%{"targets" => listed})
        }
      ]

      work_item = Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

      {:ok, _version} =
        Artifacts.push({:run, run}, work_item, "proposal", files,
          name: "main",
          stage_id: run.stage_id
        )
    end
  end

  defp builds(work_item) do
    Repo.all(
      from r in DispatchRun,
        where: r.work_item_id == ^work_item.id and r.stage_id == ^@build,
        order_by: r.attempt
    )
  end

  defp approve!(ctx, work_item) do
    {:ok, work_item} = Stages.approve(ctx.scope, work_item, nil, expect_stage: @explore)
    work_item
  end

  defp claim(ctx), do: walked_claim(ctx.key, Dispatches.now(), @body)

  # The work item with no target, and its runs that wait with none.
  defp clear_target!(work_item) do
    Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
      set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
    )

    Repo.update_all(
      from(r in DispatchRun, where: r.work_item_id == ^work_item.id and r.state == :waiting),
      set: [target_id: nil]
    )
  end

  test "after a run that ended for its missing target, another round runs in the ticket's",
       ctx do
    # The proposal has no targets.json, and the stage's first run was queued with no target.
    work_item = approve!(ctx, end_run!(ctx.work_item, understood_result()))
    clear_target!(work_item)

    assert claim(ctx) == {:ok, :none}
    assert [%{end_cause: :inputs_invalid, target_id: nil}] = builds(work_item)
    assert %WorkItem{stage_id: @build, stage_state: :escalated} = escalated = reload(work_item)

    assert {:ok, again} =
             Stages.resolve_escalation(ctx.scope, escalated, :another_round, nil,
               expect_stage: @build
             )

    shop = ctx.shop
    assert [_ended, %{id: id, state: :waiting, target_id: target_id}] = builds(work_item)
    assert target_id == shop.id

    # Each reader of the work item's target has it.
    assert WorkItem.target(again) == WorkItem.target(reload(again))
    assert [%{collection_external_ref: ref, path: "acme/shop"}] = WorkItemTarget.targets(again)
    assert ref == shop.collection_external_ref
    assert WorkItemTarget.run_targets(reload(again)) == [shop.id]

    assert {:ok, %{documents: %{target: %{path: "acme/shop"}}}} = claim(ctx)
    assert %Run{} = Repo.get_by(Run, dispatch_run_id: id)
  end

  test "an approved proposal with no targets.json: the ticket's target before its collection's",
       ctx do
    # A ticket's target is one of its adapter's collections.
    connection = Repo.get!(Apiary.Adapters.Connection, ctx.collection.connection_id)
    api = destination_fixture(ctx.scope, %{path: "acme/shop-api", connection: connection})

    Repo.update_all(from(i in Item, where: i.id == ^ctx.ticket.id),
      set: [
        target_collection_external_ref: api.collection_external_ref,
        target_system: api.system,
        target_path: api.path
      ]
    )

    work_item = approve!(ctx, end_run!(ctx.work_item, understood_result()))
    assert Enum.map(builds(work_item), & &1.target_id) == [api.id]
  end

  test "a ticket whose collection ended with no target takes that of the collection now", ctx do
    Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
      set: [
        target_collection_external_ref: nil,
        target_system: nil,
        target_path: nil,
        ended_at: DateTime.utc_now(),
        ended_reason: :disconnected
      ]
    )

    connection = Repo.get!(Apiary.Adapters.Connection, ctx.collection.connection_id)

    source_collection_fixture(ctx.scope, connection, %{
      external_ref: ctx.collection.external_ref,
      target_system: "forge.example.com",
      target_path: "acme/shop"
    })

    work_item = approve!(ctx, end_run!(ctx.work_item, understood_result()))
    assert Enum.map(builds(work_item), & &1.target_id) == [ctx.shop.id]
  end

  test "an approval takes the targets of targets.json, not the ticket's", ctx do
    work_item = approve!(ctx, end_run!(ctx.work_item, proposal([ctx.docs])))
    assert Enum.map(builds(work_item), & &1.target_id) == [ctx.docs.id]
    assert Enum.map(WorkItemTarget.targets(work_item), & &1.id) == [ctx.docs.id]
    assert WorkItem.target(work_item) == nil
  end

  @tag gate: "none"
  test "a gate none takes the targets of targets.json", ctx do
    work_item = end_run!(ctx.work_item, proposal([ctx.docs, ctx.shop]))
    assert work_item.stage_id == @build
    assert Enum.map(builds(work_item), & &1.target_id) == [ctx.docs.id, ctx.shop.id]
  end

  test "a move forward takes the targets of targets.json", ctx do
    work_item = end_run!(ctx.work_item, proposal([ctx.docs]))
    {:ok, moved} = Stages.move(ctx.scope, work_item, @build, nil, expect_stage: @explore)
    assert Enum.map(builds(moved), & &1.target_id) == [ctx.docs.id]
  end

  test "a targets.json none of whose targets is left leaves the work item with none", ctx do
    work_item = end_run!(ctx.work_item, proposal([ctx.docs]))
    Repo.delete_all(from t in Target, where: t.id == ^ctx.docs.id)

    work_item = approve!(ctx, work_item)
    assert Enum.map(builds(work_item), & &1.target_id) == [nil]
    assert WorkItemTarget.targets(reload(work_item)) == []
  end

  test "a targets.json that the store cannot read refuses the move, and writes nothing", ctx do
    work_item = end_run!(ctx.work_item, proposal([ctx.docs]))

    file = Repo.get_by!(Apiary.Artifacts.ArtifactFile, filename: "targets.json")
    {:ok, path} = Artifacts.open_file(file)
    File.rename!(path, path <> ".away")
    on_exit(fn -> File.rename(path <> ".away", path) end)

    assert Stages.move(ctx.scope, work_item, @build, nil, expect_stage: @explore) ==
             {:error, :store_unavailable}

    assert %WorkItem{stage_id: @explore, stage_state: :at_gate} = reload(work_item)
    assert builds(work_item) == []

    File.rename!(path <> ".away", path)
    {:ok, moved} = Stages.move(ctx.scope, work_item, @build, nil, expect_stage: @explore)
    assert Enum.map(builds(moved), & &1.target_id) == [ctx.docs.id]
  end

  test "a next round is store_unavailable while the store cannot read targets.json", ctx do
    work_item = approve!(ctx, end_run!(ctx.work_item, proposal([ctx.docs])))
    Repo.delete_all(from t in WorkItemTarget, where: t.work_item_id == ^work_item.id)
    clear_target!(work_item)
    assert claim(ctx) == {:ok, :none}
    assert [%{id: ended, end_cause: :inputs_invalid}] = builds(work_item)

    file = Repo.get_by!(Apiary.Artifacts.ArtifactFile, filename: "targets.json")
    {:ok, path} = Artifacts.open_file(file)
    File.rename!(path, path <> ".away")
    on_exit(fn -> File.rename(path <> ".away", path) end)

    next = fn ->
      Repo.transact(fn ->
        Dispatches.queue_next(reload(work_item), work_item.take_in, extend: true)
      end)
    end

    assert next.() == {:error, :store_unavailable}
    assert [%{id: ^ended}] = builds(work_item)
    assert %WorkItem{stage_state: :escalated} = reload(work_item)

    File.rename!(path <> ".away", path)
    assert {:ok, %DispatchRun{target_id: target_id}} = next.()
    assert target_id == ctx.docs.id
  end

  test "a ticket whose collection is no destination now: no target, and one line in the log",
       ctx do
    Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
      set: [ended_at: DateTime.utc_now(), ended_reason: :disconnected]
    )

    work_item = approve!(ctx, end_run!(ctx.work_item, understood_result()))
    assert [%{target_id: nil, run_id: run_id}] = builds(work_item)

    log = ExUnit.CaptureLog.capture_log(fn -> assert claim(ctx) == {:ok, :none} end)
    assert [%{end_cause: :inputs_invalid}] = builds(work_item)

    assert [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "inputs_invalid"))
    assert line =~ "[warning]"
    assert line =~ "run_id=#{run_id} work_item=#{work_item.public_id} input=target rule=required"
    refute line =~ "acme"
    refute line =~ work_item.title
  end

  @tag domain: "example"
  test "a domain that needs no target leaves the work item with none", ctx do
    work_item = approve!(ctx, end_run!(ctx.work_item, understood_result()))
    assert Enum.map(builds(work_item), & &1.target_id) == [nil]
    assert WorkItemTarget.targets(reload(work_item)) == []
  end
end

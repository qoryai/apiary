defmodule Apiary.WorkItems.TakeInChangeRequestTest do
  # A take in of a change request that no run opened
  # (`Apiary.WorkItems.take_in_change_request/3`): what it makes, how the work starts, a
  # take in again, and each refusal, after which nothing is left.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  import Apiary.DeliveryFixtures,
    only: [change_request_fixture: 2, seen_change_request_fixture: 2]

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Adapters.Collection
  alias Apiary.Artifacts.Version
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.WorkItems.{WorkItem, WorkItemEvent}

  @moduletag needs: [:factory, :workflow_model]

  @plan "st_2qk8vcr5td"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @triage %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}

  setup do
    %{scope: scope} = sign_up_fixture()
    connection = ticket_connection_fixture(scope)

    collection =
      source_collection_fixture(scope, connection, %{
        external_ref: "R_shop",
        title: "example/shop",
        target_system: "code.example.com",
        target_path: "example/shop"
      })

    process!(scope, [@build, @verify])
    %{scope: scope, connection: connection, collection: collection}
  end

  # Plan, which has no workflow, then the stages `later` of Build and Verify, each with
  # one.
  defp process!(scope, later) do
    stages =
      [stage(@plan, "Plan", nil)] ++
        for(
          {id, name, workflow} <- [
            {@build, "Build", "implement-changes"},
            {@verify, "Verify", "verify-changes"}
          ],
          id in later,
          do: stage(id, name, workflow)
        ) ++
        for {id, name} <- [{@build, "Build"}, {@verify, "Verify"}], id not in later do
          stage(id, name, nil)
        end

    {:ok, version} =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => stages
      })

    version
  end

  defp stage(id, name, workflow) do
    %{
      "id" => id,
      "name" => name,
      "inputs" => [],
      "sequence" => if(workflow, do: [%{"workflow" => workflow}], else: []),
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }
  end

  # Triage, a process that starts on new feedback and picks the stage the work starts at.
  defp starts!(scope),
    do: Apiary.StagesFixtures.starts_fixture(scope.workspace, [@triage], "triage")

  defp seen!(ctx, attrs \\ []) do
    seen_change_request_fixture(
      ctx.scope.organisation.id,
      [
        adapter_id: ctx.connection.adapter_id,
        collection: "R_shop",
        path: "example/shop",
        external_ref: "#44",
        title: "Keep the sale price",
        body: "The basket drops it.",
        write_path: "fix-price"
      ] ++ attrs
    )
  end

  defp comment!(row, text, ago) do
    Repo.insert!(%Fact{
      organisation_id: row.organisation_id,
      adapter_id: row.adapter_id,
      change_request_id: row.id,
      kind: "change.review_commented",
      key: "k#{System.unique_integer([:positive])}",
      state: :open,
      summary: "A line.",
      comment_author_name: "Riley Example",
      comment_text: text,
      comment_url: "https://code.example.com/example/shop/pull/44#c1",
      reported_at: DateTime.add(DateTime.utc_now(), -ago, :minute)
    })
  end

  defp take_in(ctx, row, attrs \\ %{}),
    do: WorkItems.take_in_change_request(ctx.scope, row.public_id, attrs)

  # What a take in writes, counted.
  defp written do
    for schema <- [WorkItem, WorkItemEvent, DispatchRun, Version, Entry],
        do: Repo.aggregate(schema, :count)
  end

  describe "with a process that picks the start" do
    test "makes a work item of the change request and queues its start run", ctx do
      starts!(ctx.scope)
      row = seen!(ctx)
      comment!(row, "Older.", 60)
      newest = comment!(row, "@qory finish this.", 20)

      assert {:ok, work_item} = take_in(ctx, row, %{"first_instruction" => "Check abroad."})

      assert %WorkItem{
               state: :exploring,
               number: 1,
               take_in: 1,
               stage_id: nil,
               item_id: nil,
               external_ref: nil,
               url: url,
               title: "Keep the sale price",
               collection_title: "example/shop",
               target_collection_external_ref: "R_shop",
               target_system: "code.example.com",
               target_path: "example/shop",
               first_instruction: "Check abroad.",
               source_comment: "@qory finish this.",
               source_comment_author: "Riley Example",
               start_stage_id: nil
             } = work_item

      assert url == row.url
      assert work_item.place_name == "1-keep-the-sale-price"
      assert work_item.source_change_request_id == row.id
      assert work_item.connection_id == ctx.connection.id
      assert work_item.owner_id == ctx.scope.user.id
      assert work_item.taken_in_by_id == ctx.scope.user.id
      assert work_item.source_comment_at == newest.reported_at

      triage = Apiary.StagesFixtures.start_id("triage")

      assert [%DispatchRun{stage_id: nil, list_entry_id: ^triage, take_in: 1}] =
               Repo.all(DispatchRun)

      assert %Fact{handled_at: %DateTime{}} = Repo.get!(Fact, newest.id)
      assert [%{handled_at: nil}] = Repo.all(from f in Fact, where: f.id != ^newest.id)

      assert [%WorkItemEvent{kind: :taken_in, data: %{"take_in" => 1, "before" => nil}}] =
               Repo.all(from e in WorkItemEvent, where: e.work_item_id == ^work_item.id)

      assert [%Entry{action: "work_item.take_in", details: %{"take_in" => 1}}] =
               Repo.all(from e in Entry, where: e.action == "work_item.take_in")

      assert %Version{number: 1} = version = Artifacts.newest(work_item, "change-description")
      assert version.files |> hd() |> Map.get(:filename) == "change-description.md"
    end

    test "ignores a stage the page sends", ctx do
      starts!(ctx.scope)
      assert {:ok, work_item} = take_in(ctx, seen!(ctx), %{stage: @build})
      assert %WorkItem{stage_id: nil, start_stage_id: nil} = work_item
    end

    test "with no comment: none goes with it", ctx do
      starts!(ctx.scope)
      assert {:ok, work_item} = take_in(ctx, seen!(ctx))
      assert %WorkItem{source_comment: nil, source_comment_author: nil} = work_item
      assert work_item.source_comment_at == nil
    end
  end

  describe "with no process that picks the start" do
    test "starts at the stage the person picked, and skips each stage before it", ctx do
      assert {:ok, work_item} = take_in(ctx, seen!(ctx), %{"stage" => @verify})
      assert %WorkItem{stage_id: @verify, start_stage_id: @verify, start_reason: nil} = work_item

      assert [{@plan, "started_later"}, {@build, "started_later"}] =
               for(skip <- Stages.stage_skips(work_item), do: {skip.stage_id, skip.reason})

      assert [%DispatchRun{stage_id: @verify, workflow: "verify-changes"}] =
               Repo.all(DispatchRun)
    end

    test "refuses no stage, the first, one with no workflow and one of no process", ctx do
      process!(ctx.scope, [@verify])
      row = seen!(ctx)
      before = written()

      for stage <- [nil, "", @plan, @build, "st_aaaaaaaaaa", %{"a" => 1}] do
        assert take_in(ctx, row, %{stage: stage}) == {:error, :not_start_stage}
      end

      assert written() == before
    end
  end

  describe "a take in again" do
    test "brings back the work item that a member closed, its start cleared", ctx do
      starts!(ctx.scope)
      row = seen!(ctx)
      {:ok, first} = take_in(ctx, row)

      Repo.update_all(from(w in WorkItem, where: w.id == ^first.id),
        set: [start_stage_id: @build, start_reason: "It is written."]
      )

      {:ok, closed} = WorkItems.close(ctx.scope, first)

      assert {:ok, again} = take_in(ctx, row)
      assert again.id == closed.id
      assert %WorkItem{state: :exploring, take_in: 2, number: 1, closed_at: nil} = again
      assert %WorkItem{stage_id: nil, start_stage_id: nil, start_reason: nil} = again

      assert %WorkItemEvent{data: %{"take_in" => 2, "before" => %{"state" => "closed"}}} =
               Repo.one(
                 from e in WorkItemEvent,
                   where: e.kind == :taken_in and fragment("?->>'take_in' = '2'", e.data)
               )

      assert [%DispatchRun{take_in: 2, stage_id: nil}] =
               Repo.all(from r in DispatchRun, where: r.take_in == 2)
    end

    test "stores the change description again where its text changed, and tells the pages",
         ctx do
      row = seen!(ctx)
      {:ok, work_item} = take_in(ctx, row, %{"stage" => @verify})
      {:ok, _closed} = WorkItems.close(ctx.scope, work_item)
      Phoenix.PubSub.subscribe(Apiary.PubSub, Artifacts.topic(work_item))

      # The same text: no new version, and nothing to tell.
      assert {:ok, _again} = take_in(ctx, row, %{"stage" => @verify})
      refute_received {:artifact_pushed, _work_item, _version}

      {:ok, _closed} = WorkItems.close(ctx.scope, Apiary.Stages.at_row(Repo.reload!(work_item)))
      Repo.update_all(from(c in ChangeRequest, where: c.id == ^row.id), set: [title: "Keep it"])

      assert {:ok, _again} = take_in(ctx, row, %{"stage" => @verify})
      %Version{number: 2, public_id: id} = Artifacts.newest(work_item, "change-description")
      assert_received {:artifact_pushed, _work_item, ^id}
    end
  end

  describe "is refused, and writes nothing" do
    setup ctx do
      starts!(ctx.scope)
      :ok
    end

    test "for a change request that is no longer open", ctx do
      gone = seen!(ctx, external_ref: "#1")
      Repo.delete!(gone)

      # One a run opened.
      run =
        change_request_fixture(work_item_fixture(ctx.scope),
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          url: "https://code.example.com/example/shop/pull/31"
        )

      # One that another workspace lists and took in: its work item is not held.
      other = workspace_fixture(ctx.scope.organisation)

      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "R_elsewhere",
        workspace_id: other.id
      })

      elsewhere = seen!(ctx, external_ref: "#5", collection: "R_elsewhere")
      source_work_item_fixture(%{ctx.scope | workspace: other}, elsewhere)

      rows = [
        seen!(ctx, external_ref: "#2", state: :closed, ended_at: DateTime.utc_now()),
        seen!(ctx, external_ref: "#3", state: :accepted, ended_at: DateTime.utc_now()),
        seen!(ctx, external_ref: "#4", collection: "R_other"),
        run,
        elsewhere,
        gone
      ]

      before = written()
      for row <- rows, do: assert(take_in(ctx, row) == {:error, :not_open})

      # Its collection ended.
      shop = seen!(ctx, external_ref: "#6")

      Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
        set: [ended_at: DateTime.utc_now(), ended_reason: "not_listed"]
      )

      assert take_in(ctx, shop) == {:error, :not_open}

      assert WorkItems.take_in_change_request(ctx.scope, "cr_0000000000000000", %{}) ==
               {:error, :not_open}

      assert written() == before
    end

    test "for one of another organisation", ctx do
      %{scope: other} = sign_up_fixture()

      row =
        seen_change_request_fixture(other.organisation.id,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          write_path: "fix"
        )

      before = written()
      assert take_in(ctx, row) == {:error, :not_open}
      assert written() == before
    end

    test "for one taken in already: live, done, or in another workspace", ctx do
      live = seen!(ctx, external_ref: "#1")
      {:ok, %WorkItem{number: number}} = take_in(ctx, live)

      done = seen!(ctx, external_ref: "#2")

      done_item =
        ctx.scope
        |> source_work_item_fixture(done)
        |> Ecto.Changeset.change(
          state: :closed,
          closed_at: DateTime.utc_now(),
          stage_id: @verify,
          stage_state: :done,
          stage_round: 1,
          stage_entry: 0
        )
        |> Repo.update!()

      Apiary.StagesFixtures.place_row!(done_item)

      elsewhere = seen!(ctx, external_ref: "#3")
      workspace = workspace_fixture(ctx.scope.organisation)

      workspace_scope(ctx.scope.user, workspace)
      |> source_work_item_fixture(elsewhere)
      |> Ecto.Changeset.change(state: :undone)
      |> Repo.update!()

      before = written()
      assert take_in(ctx, live) == {:error, {:taken, number}}
      assert take_in(ctx, done) == {:error, {:taken, done_item.number}}
      assert take_in(ctx, elsewhere) == {:error, {:taken, nil}}
      assert written() == before
    end

    test "for one that a run could not write to", ctx do
      Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
        set: [default_ref: "main"]
      )

      before = written()

      for row <- [
            seen!(ctx, external_ref: "#1", write_path: nil),
            seen!(ctx, external_ref: "#2", write_path: "main")
          ],
          do: assert(take_in(ctx, row) == {:error, :unwritable})

      assert written() == before
    end

    test "for a person who may no longer take one in", ctx do
      row = seen!(ctx)
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.TakesNothingIn)
      before = written()
      assert take_in(ctx, row) == {:error, :forbidden}
      assert written() == before
    end

    test "where no stage after the first has a workflow", ctx do
      process!(ctx.scope, [])
      starts!(ctx.scope)
      row = seen!(ctx)
      before = written()
      assert take_in(ctx, row) == {:error, :no_start_stage}
      assert written() == before
    end

    test "for an instruction a run's input refuses", ctx do
      row = seen!(ctx)
      before = written()

      assert {:error, %Ecto.Changeset{} = changeset} =
               take_in(ctx, row, %{first_instruction: "a\u0000b"})

      assert changeset.errors[:first_instruction]
      assert written() == before
      assert Repo.all(from f in Fact, where: not is_nil(f.handled_at)) == []
    end
  end
end

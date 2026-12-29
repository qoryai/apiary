defmodule Apiary.Dispatches.WritableChangesTest do
  # A run that names a change request (`Apiary.Stages.queue_fact_run/3`, `named:`): what
  # its claim writes to its documents and its credentials, what ends it before its first
  # session, and which runs have the name (`Apiary.Dispatches.WritableChanges`,
  # `Apiary.Runs.RunCredentials.change_request_entries/6`).
  # Not async: the artifact store is the application's setting.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  import Apiary.DeliveryFixtures,
    only: [change_request_fixture: 2, seen_change_request_fixture: 2]

  import Apiary.DispatchedRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures, only: [newest_run: 1]
  import Apiary.WorkItemsFixtures

  alias Apiary.{ChangeRequests, Dispatches, Processes, Stages}
  alias Apiary.Adapters.{Collection, Connection, Feed}
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Dispatches.{DispatchRun, WritableChanges, WritePlace}
  alias Apiary.Nodes.Node
  alias Apiary.Policy.ComposedConfiguration
  alias Apiary.Runs.{PushedCommit, Run, RunCredential, RunCredentials}
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.DocumentsCheck

  @moduletag needs: [:factory, :workflow_model]

  @build "st_6ns22c4pav"
  @apply [
    %{
      "hosts" => ["git.example.com"],
      "scheme" => "basic",
      "username" => "token-user",
      "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
    },
    %{
      "hosts" => ["api.git.example.com"],
      "scheme" => "bearer",
      "paths" => ["/repos/{target.path}", "/repos/{target.path}/*"]
    }
  ]

  @vendored Path.expand("../../fixtures/contract", __DIR__)
  @base "https://qory.dev/contracts/"

  defmodule Resolver do
    @moduledoc false
    @behaviour JSV.Resolver

    @impl JSV.Resolver
    def resolve("https://qory.dev/contracts/" <> path, roots) do
      Enum.find_value(roots, {:error, {:not_vendored, path}}, fn root ->
        case File.read(Path.join(root, path)) do
          {:ok, json} -> Jason.decode(json)
          _none -> nil
        end
      end)
    end

    def resolve(url, _roots), do: {:error, {:not_vendored, url}}
  end

  setup do
    %{scope: scope} = sign_up_fixture()
    place = handover_place_fixture(scope)
    connection = ticket_connection_fixture(scope)

    set!(Node, connection.adapter_id,
      source_apply: @apply,
      targets: true,
      change_kinds: ["pull-request"],
      change_nouns: %{"pull-request" => %{"one" => "pull request", "other" => "pull requests"}}
    )

    shop = collection!(scope, connection, "R_shop", "acme/shop")
    web = collection!(scope, connection, "R_web", "acme/web")
    _version = process!(scope)
    list!(scope)

    work_item =
      work_item_fixture(scope,
        connection_id: connection.id,
        target_collection_external_ref: "R_shop"
      )

    Apiary.StagesFixtures.place_row!(work_item.id, stage_id: @build, stage_state: :at_gate)

    ctx = %{scope: scope, connection: connection, shop: shop, web: web, work_item: work_item}
    Map.merge(place, ctx)
  end

  defp set!(schema, id, fields),
    do: {1, _rows} = Repo.update_all(from(r in schema, where: r.id == ^id), set: fields)

  defp collection!(scope, connection, ref, path) do
    source_collection_fixture(scope, connection, %{
      external_ref: ref,
      target_collection_external_ref: ref,
      target_system: "forge.example.com",
      target_path: path
    })
  end

  # One stage, Build, with no `shared_run`.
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

  # Fix failed checks, a process that starts on failed checks.
  defp list!(scope) do
    Apiary.StagesFixtures.starts_fixture(scope.workspace, [
      %{
        "id" => "fix-checks",
        "workflow" => "fix-checks",
        "when" => %{"event" => "change.checks_failed"}
      }
    ])
  end

  # A change request of shop that no run opened, as an adapter reported it.
  defp seen!(ctx, attrs \\ []) do
    defaults = [
      adapter_id: ctx.connection.adapter_id,
      collection: "R_shop",
      external_ref: "#44",
      write_path: "fix-total"
    ]

    seen_change_request_fixture(ctx.scope.organisation.id, Keyword.merge(defaults, attrs))
  end

  # A run of Fix failed checks for the work item, that names `row` (nil for none), with its walk
  # resolved at `level`. `opts` are those of `Stages.queue_fact_run/3`.
  defp queued!(ctx, row, level \\ :write, opts \\ []) do
    opts = if row, do: [named: row.id] ++ opts, else: opts

    {:ok, run} =
      Repo.transact(fn ->
        Stages.queue_fact_run(ctx.work_item, Apiary.StagesFixtures.start_id("fix-checks"), opts)
      end)

    walk!(run, level)
    run
  end

  defp walk!(run, level) do
    section = %{"extends" => %{"git" => "https://code.example.com/team/stacks", "ref" => "v1"}}
    walk_resolved!(run, origin: :setting, document: section, access_level: level)
  end

  defp claim(ctx), do: Dispatches.claim(ctx.key, Dispatches.now(), "")

  # The documents of the run of the queue `queued`, claimed.
  defp documents!(ctx, queued) do
    assert {:ok, %{run: %DispatchRun{id: id}, registered: %Run{} = run}} = claim(ctx)
    assert id == queued.id
    {run, run.id |> then(&Repo.get!(Run, &1)) |> Map.get(:run_documents) |> Jason.decode!()}
  end

  defp entries(run),
    do: Repo.all(from c in RunCredential, where: c.run_id == ^run.id, order_by: c.name)

  defp refs(entry), do: entry.apply |> Enum.map(& &1["push_refs"]) |> Enum.uniq()

  # The claim ended `queued` before it started, with nothing left of it.
  defp refused!(ctx, queued) do
    assert {:ok, :none} = claim(ctx)

    assert %DispatchRun{
             state: :ended,
             end_cause: :change_request_unwritable,
             result_outcome: :error
           } = Repo.get!(DispatchRun, queued.id)

    assert Repo.aggregate(RunCredential, :count) == 0
    assert Repo.one(from r in Run, where: r.dispatch_run_id == ^queued.id).run_documents == nil
  end

  defp ended!(run),
    do: run |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended) |> Repo.update!()

  describe "the trigger of a run of the list" do
    test "is member where a member started its entry", ctx do
      assert {:ok, _work_item} =
               Stages.member_start(
                 ctx.scope,
                 ctx.work_item,
                 Apiary.StagesFixtures.start_id("fix-checks"),
                 expect_stage: @build
               )

      run = newest_run(ctx.work_item)
      walk!(run, :write)

      {_run, documents} = documents!(ctx, run)
      assert documents["trigger"] == "member"

      # The process of Fix failed checks starts on an event too.
      assert documents["unfinished_held"] == true
      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())
    end

    test "is absent where no member started it", ctx do
      {_run, documents} = documents!(ctx, queued!(ctx, nil))
      refute Map.has_key?(documents, "trigger")
    end
  end

  describe "the documents of a named run" do
    test "list the change request once, with write access and a shared run", ctx do
      row = seen!(ctx)
      {_run, documents} = documents!(ctx, queued!(ctx, row))

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_shop",
                 "ref" => "#44",
                 "write_path" => "fix-total",
                 "why" => "named"
               }
             ]

      assert documents["access"] == "write"
      assert documents["shared_run"] == true
      assert documents["must_understand"] == ["/change_requests", "/write_place"]
      refute Map.has_key?(documents, "read_targets")
      refute Map.has_key?(documents, "base_held")

      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())
    end

    test "have the base the change request merges into, which qory must understand", ctx do
      {_run, documents} = documents!(ctx, queued!(ctx, seen!(ctx, base_ref: "release")))
      assert [%{"base_ref" => "release"}] = documents["change_requests"]

      assert documents["must_understand"] == [
               "/change_requests",
               "/change_requests/0/base_ref",
               "/write_place"
             ]

      assert {:ok, _} = JSV.validate(documents, validator())
    end

    test "have no list for a run that names none", ctx do
      seen!(ctx)
      {run, documents} = documents!(ctx, queued!(ctx, nil, :read))
      refute Map.has_key?(documents, "change_requests")
      assert documents["must_understand"] == ["/write_place"]
      assert documents["access"] == "read"
      assert [%RunCredential{name: "work-1"}] = entries(run)
    end

    test "have no list for the run after it", ctx do
      named = queued!(ctx, seen!(ctx))
      {_run, documents} = documents!(ctx, named)
      assert [_item] = documents["change_requests"]
      ended!(Repo.get!(DispatchRun, named.id))

      next = queued!(ctx, nil)
      assert next.named_change_request_id == nil
      {_run, documents} = documents!(ctx, next)
      refute Map.has_key?(documents, "change_requests")
    end

    test "have the list for a run queued again for its image, or that continues it once it paused",
         ctx do
      row = seen!(ctx)
      named = queued!(ctx, row)
      {_run, _documents} = documents!(ctx, named)

      {:error, :undone} =
        Repo.transact(fn ->
          {:ok, again} = Repo.get!(DispatchRun, named.id) |> ended!() |> requeued()
          assert again.image_requeue
          assert again.named_change_request_id == row.id
          {:error, :undone}
        end)

      {:ok, continuation} =
        Repo.transact(fn ->
          Repo.get!(DispatchRun, named.id) |> ended!() |> Dispatches.requeue_for_pause(nil, nil)
        end)

      assert continuation.named_change_request_id == row.id
      assert continuation.list_entry_id == Apiary.StagesFixtures.start_id("fix-checks")
      walk!(continuation, :write)
      {_run, documents} = documents!(ctx, continuation)
      assert [%{"ref" => "#44", "why" => "named"}] = documents["change_requests"]
    end

    defp requeued(run), do: Dispatches.requeue_for_image(run)

    defp validator do
      forager =
        case Apiary.ContractFixtures.contract_dir() do
          nil -> []
          dir -> [Path.expand("../..", dir)]
        end

      JSV.build!(%{"$ref" => @base <> "run/v1/documents.schema.json"},
        resolver: {Resolver, [@vendored | forager]},
        formats: true
      )
    end
  end

  describe "where a named run may push" do
    test "is the work item's branch, the change request's and qory's other branch", ctx do
      row = seen!(ctx)
      {run, _documents} = documents!(ctx, queued!(ctx, row))
      branch = "refs/heads/qory/" <> ctx.work_item.place_name

      assert [%RunCredential{name: "push-1"} = push, %RunCredential{name: "work-1"} = work] =
               entries(run)

      name = RunCredentials.folder_name(%{collection: "R_shop", ref: "#44"})
      assert refs(push) == [[branch, "refs/heads/fix-total", branch <> "-" <> name]]
      assert refs(work) == [nil]
      assert RunCredentials.others(run) == []
    end

    # The place, the fallback place and the write paths a run may not take all come from
    # the workspace type: the example domain writes `drafts/`, so `qory/` is free there.
    test "comes from the workspace type", ctx do
      with_domain(ctx.scope, "example")
      row = seen!(ctx, write_path: "qory/fix-total")
      {run, documents} = documents!(ctx, queued!(ctx, row))
      ref = "drafts/" <> ctx.work_item.place_name
      assert %{"kind" => "draft_reply", "ref" => ^ref} = documents["write_place"]

      assert [%RunCredential{name: "push-1"} = push, %RunCredential{name: "work-1"}] =
               entries(run)

      name = RunCredentials.folder_name(%{collection: "R_shop", ref: "#44"})
      place = "refs/heads/" <> ref
      assert refs(push) == [[place, "refs/heads/qory/fix-total", place <> "." <> name]]
    end

    test "is never a place of the workspace type's runs", ctx do
      with_domain(ctx.scope, "example")
      row = seen!(ctx, write_path: "drafts/other")
      refused!(ctx, queued!(ctx, row))
    end

    test "is the work item's branch alone for a run that names none", ctx do
      seen!(ctx)
      {run, _documents} = documents!(ctx, queued!(ctx, nil))
      assert [%RunCredential{name: "push-1"} = push, _work] = entries(run)
      assert refs(push) == [["refs/heads/qory/" <> ctx.work_item.place_name]]
    end

    test "is nothing with an adapter that issues no credential", ctx do
      set!(Node, ctx.connection.adapter_id, source_apply: nil)

      for collection <- ["R_shop", "R_web"] do
        named = queued!(ctx, seen!(ctx, collection: collection, external_ref: collection))
        {run, documents} = documents!(ctx, named)
        assert [%{"collection" => ^collection}] = documents["change_requests"]
        assert entries(run) == []
        ended!(Repo.get!(DispatchRun, named.id))
      end
    end

    test "is in the change request's collection, which is the target of that run alone",
         ctx do
      named = queued!(ctx, seen!(ctx, collection: "R_web"))
      {run, documents} = documents!(ctx, named)
      branch = "refs/heads/qory/" <> ctx.work_item.place_name

      assert documents["target"]["collection"] == "R_web"
      assert [%{"collection" => "R_web", "why" => "named"}] = documents["change_requests"]
      refute Map.has_key?(documents, "read_targets")
      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())

      name = RunCredentials.folder_name(%{collection: "R_web", ref: "#44"})
      assert [push, work] = entries(run)
      assert refs(push) == [[branch, "refs/heads/fix-total", branch <> "-" <> name]]
      assert [%{"collection_id" => id, "external_ref" => "R_web"}] = work.resources
      assert id == ctx.web.id

      ended!(Repo.get!(DispatchRun, named.id))
      {next, documents} = documents!(ctx, queued!(ctx, nil))
      assert documents["target"]["collection"] == "R_shop"
      assert Enum.map(entries(next), & &1.name) == ["push-1", "work-1"]
    end

    test "has qory's name for a change request's folder" do
      name = &RunCredentials.folder_name(%{collection: &1, ref: &2})
      sha = fn text -> :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) end

      assert name.("R_shop", "#44") == "r-shop-44-" <> String.slice(sha.("R_shop\0#44"), 0, 8)
      assert name.("--", "!") == String.slice(sha.("--\0!"), 0, 8)

      # Lower case one character for one, as Go's: the capital I with a dot above is i, the
      # Kelvin sign k, and other letters out of a to z are a dash.
      assert name.("\u0130x", "\u212A\u00C9t\u00E9") ==
               "ix-k-t-" <> String.slice(sha.("\u0130x\0\u212A\u00C9t\u00E9"), 0, 8)

      long = String.duplicate("a", 39) <> "/b"

      assert name.(long, "1") ==
               String.duplicate("a", 39) <> "-" <> String.slice(sha.(long <> "\0" <> "1"), 0, 8)
    end
  end

  describe "what a click can check before the run (writable?/2)" do
    defp writable?(ctx, row), do: WritableChanges.writable?(row, ctx.work_item)

    test "is what the claim checks of the change request", ctx do
      assert writable?(ctx, seen!(ctx))

      for {attrs, ref} <- [
            {[write_path: nil], "#45"},
            {[write_path: "main", base_ref: "main"], "#46"},
            {[state: :closed, ended_at: ~U[2026-11-21 09:00:00.000000Z]], "#47"},
            {[write_path: "qory/wi_0000000000000000"], "#48"},
            {[collection: "R_other"], "#49"}
          ] do
        refute writable?(ctx, seen!(ctx, [external_ref: ref] ++ attrs)), inspect(attrs)
      end

      row = seen!(ctx, external_ref: "#50")
      set!(Collection, ctx.shop.id, default_ref: "fix-total")
      refute writable?(ctx, row)
      set!(Collection, ctx.shop.id, default_ref: nil)
      set!(Connection, ctx.connection.id, state: :pending, connected_at: nil)
      refute writable?(ctx, row)
    end

    test "is false for a change request that a run opened, or of another workspace", ctx do
      opened =
        Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          external_ref: "#44",
          write_path: "fix-total"
        )

      refute writable?(ctx, opened)

      {:ok, there} =
        Apiary.Organisations.create_workspace(ctx.scope, %{
          "name" => "Elsewhere",
          "domain" => "software"
        })

      row = seen!(ctx, collection: "R_web")
      assert writable?(ctx, row)
      set!(Collection, ctx.web.id, workspace_id: there.id)
      refute writable?(ctx, row)
    end
  end

  describe "a named run ends before its first session" do
    for {title, attrs} <- [
          {"has no write_path any more", [write_path: nil]},
          {"has a write_path that is its base", [write_path: "main", base_ref: "main"]},
          {"is closed", [state: :closed, ended_at: ~U[2026-11-21 09:00:00.000000Z]]},
          {"is accepted", [state: :accepted, ended_at: ~U[2026-11-21 09:00:00.000000Z]]},
          {"is of a collection the organisation does not have", [collection: "R_other"]},
          {"has a write_path that is no ref", [write_path: "two words"]},
          {"has a write_path on qory's branches", [write_path: "qory/wi_0000000000000000"]}
        ] do
      test "where the change request #{title}", ctx do
        row = seen!(ctx)
        queued = queued!(ctx, row)
        set!(ChangeRequest, row.id, unquote(Macro.escape(attrs)))
        refused!(ctx, queued)
      end
    end

    test "where its write_path is its collection's default_ref", ctx do
      row = seen!(ctx)
      queued = queued!(ctx, row)
      set!(Collection, ctx.shop.id, default_ref: "fix-total")
      assert WritableChanges.writes_default_ref?(row)
      refused!(ctx, queued)
    end

    test "where a run opened the change request", ctx do
      row =
        Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          external_ref: "#44",
          write_path: "fix-total"
        )

      refused!(ctx, queued!(ctx, row))
    end

    test "where another work item was taken in from the change request", ctx do
      row = seen!(ctx)
      queued = queued!(ctx, row)
      other = work_item_fixture(ctx.scope, external_ref: "acme/shop#99")
      set!(WorkItem, other.id, source_change_request_id: row.id, external_ref: nil, item_id: nil)
      refused!(ctx, queued)
    end

    test "where the change request is another adapter's", ctx do
      other = ticket_connection_fixture(ctx.scope)
      set!(Node, other.adapter_id, source_apply: @apply, targets: true)
      collection!(ctx.scope, other, "R_web", "acme/web")
      refused!(ctx, queued!(ctx, seen!(ctx, adapter_id: other.adapter_id, collection: "R_web")))
    end

    test "where its collection is another workspace's", ctx do
      queued = queued!(ctx, seen!(ctx, collection: "R_web"))

      {:ok, there} =
        Apiary.Organisations.create_workspace(ctx.scope, %{
          "name" => "Elsewhere",
          "domain" => "software"
        })

      set!(Collection, ctx.web.id, workspace_id: there.id)
      refused!(ctx, queued)
    end

    test "where its collection is no workspace's, or ended", ctx do
      queued = queued!(ctx, seen!(ctx, collection: "R_web"))
      set!(Collection, ctx.web.id, workspace_id: nil)
      refused!(ctx, queued)

      set!(Collection, ctx.web.id,
        workspace_id: ctx.scope.workspace.id,
        ended_at: DateTime.utc_now(),
        ended_reason: :not_listed
      )

      refused!(ctx, queued!(ctx, seen!(ctx, collection: "R_web", external_ref: "#45")))
    end

    test "where its collection's connection is not connected", ctx do
      queued = queued!(ctx, seen!(ctx))
      set!(Connection, ctx.connection.id, state: :pending, connected_at: nil)
      refused!(ctx, queued)
    end

    # The work item's target moved to the collection ref `ref`, at the work item's address,
    # and the run in it.
    defp retarget!(ctx, queued, ref) do
      set!(WorkItem, ctx.work_item.id, target_collection_external_ref: ref)
      moved = Repo.get!(WorkItem, ctx.work_item.id)
      target = WorkItem.target(moved)
      target_id = Apiary.Runs.Target.id_of(moved.organisation_id, moved.workspace_id, target)
      set!(Apiary.Runs.Target, target_id, system: target.system, path: target.path)
      set!(DispatchRun, queued.id, target_id: target_id)
    end

    test "where its collection and the target are one place by the ref alone", ctx do
      queued = queued!(ctx, seen!(ctx, collection: "R_web"))
      retarget!(ctx, queued, "R_web")
      refused!(ctx, queued)
    end

    test "where its collection and the target are one place by the address alone", ctx do
      queued = queued!(ctx, seen!(ctx))
      retarget!(ctx, queued, "R_old")
      refused!(ctx, queued)
    end

    test "where the two places' credentials would overlap on a host", ctx do
      shared = [%{"hosts" => ["git.example.com"], "scheme" => "basic", "username" => "u"}]
      set!(Node, ctx.connection.adapter_id, source_apply: shared)
      queued = queued!(ctx, seen!(ctx, collection: "R_web"))
      retarget!(ctx, queued, "R_shop")
      refused!(ctx, queued)
    end

    for level <- [:read, :write_no_push] do
      test "where its workflow has #{level} access", ctx do
        refused!(ctx, queued!(ctx, seen!(ctx), unquote(level)))
      end
    end

    test "and says so with its integration's word", ctx do
      queued = queued!(ctx, seen!(ctx))
      set!(ChangeRequest, queued.named_change_request_id, write_path: nil)
      refused!(ctx, queued)
      ended = Repo.get!(DispatchRun, queued.id)
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      assert StopCause.text(ended, work_item) == "Qory can't change this pull request."

      # An integration with no word for it, and a change request that is gone.
      set!(Node, ctx.connection.adapter_id, change_nouns: nil)
      assert StopCause.text(ended, work_item) == "Qory can't change this change request."
      gone = %{ended | named_change_request_id: nil}
      assert StopCause.text(gone, work_item) == "Qory can't change this change request."
    end
  end

  describe "the change request a work item was taken in from" do
    # The work item taken in from `row`, a work item with no ticket.
    defp source!(ctx, row) do
      set!(WorkItem, ctx.work_item.id,
        source_change_request_id: row.id,
        item_id: nil,
        external_ref: nil
      )

      row
    end

    test "is in the documents of a run that writes, and its push may reach it", ctx do
      source!(ctx, seen!(ctx))
      {run, documents} = documents!(ctx, queued!(ctx, nil))

      assert [%{"ref" => "#44", "write_path" => "fix-total", "why" => "source"}] =
               documents["change_requests"]

      assert {:ok, _} = JSV.validate(documents, validator())
      branch = "refs/heads/qory/" <> ctx.work_item.place_name
      name = RunCredentials.folder_name(%{collection: "R_shop", ref: "#44"})
      assert [%RunCredential{name: "push-1"} = push, _work] = entries(run)
      assert refs(push) == [[branch, "refs/heads/fix-total", branch <> "-" <> name]]
    end

    test "is in the documents of a start run, which gets no push entry", ctx do
      source!(ctx, seen!(ctx, collection: "R_web"))
      queued = queued!(ctx, nil)
      # A run of the list with no stage is the start run (`Stages.start_run?/1`).
      set!(DispatchRun, queued.id, stage_id: nil)

      Apiary.StagesFixtures.update_work_item!(ctx.work_item.id,
        stage_id: nil,
        stage_state: nil,
        state: :exploring
      )

      {run, documents} = documents!(ctx, queued)

      assert documents["access"] == "write"
      assert [%{"collection" => "R_web", "why" => "source"}] = documents["change_requests"]

      assert Enum.map(entries(run), &{&1.name, &1.purpose}) ==
               [{"work-1", :work}, {"work-2", :work}]
    end

    test "is listed once where a member names it too", ctx do
      row = source!(ctx, seen!(ctx))
      {_run, documents} = documents!(ctx, queued!(ctx, row))
      assert [%{"why" => "source"}] = documents["change_requests"]
    end

    test "ends a run that names it too as a named one does, where it may not write there",
         ctx do
      row = source!(ctx, seen!(ctx))
      refused!(ctx, queued!(ctx, row, :read))

      opened =
        Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          external_ref: "#45",
          write_path: "fix-tax"
        )

      source!(ctx, opened)
      refused!(ctx, queued!(ctx, opened))
    end

    for level <- [:read, :write_no_push] do
      test "is in the documents, and gives no push, of a run with #{level} access", ctx do
        source!(ctx, seen!(ctx))
        {run, documents} = documents!(ctx, queued!(ctx, nil, unquote(level)))
        assert documents["access"] == Atom.to_string(unquote(level)) |> String.replace("_", "-")
        assert [%{"ref" => "#44", "why" => "source"}] = documents["change_requests"]
        assert {:ok, _} = JSV.validate(documents, validator())
        assert [%RunCredential{name: "work-1"}] = entries(run)
      end
    end

    test "of another collection gives a run that does not write its work entry alone", ctx do
      source!(ctx, seen!(ctx, collection: "R_web"))
      {run, documents} = documents!(ctx, queued!(ctx, nil, :read))
      assert [%{"collection" => "R_web", "why" => "source"}] = documents["change_requests"]

      assert Enum.map(entries(run), &{&1.name, &1.purpose, &1.access}) ==
               [{"work-1", :work, :read}, {"work-2", :work, :read}]
    end

    for {title, attrs} <- [
          {"closed", [state: :closed, ended_at: ~U[2026-11-21 09:00:00.000000Z]]},
          {"accepted", [state: :accepted, ended_at: ~U[2026-11-21 09:00:00.000000Z]]},
          {"its own base", [write_path: "main", base_ref: "main"]},
          {"on qory's branches", [write_path: "qory/wi_0000000000000000"]}
        ] do
      test "is listed as it stands, for a run that pushes nothing, where it is #{title}",
           ctx do
        row = source!(ctx, seen!(ctx))
        set!(ChangeRequest, row.id, unquote(Macro.escape(attrs)))
        {run, documents} = documents!(ctx, queued!(ctx, nil, :read))
        assert [%{"ref" => "#44", "why" => "source"}] = documents["change_requests"]
        assert documents["shared_run"] == true
        assert [%RunCredential{name: "work-1"}] = entries(run)
      end
    end

    test "is left out of a run that pushes nothing where its collection is no workspace's",
         ctx do
      source!(ctx, seen!(ctx, collection: "R_web"))
      set!(Collection, ctx.web.id, workspace_id: nil)
      {run, documents} = documents!(ctx, queued!(ctx, nil, :read))
      refute Map.has_key?(documents, "change_requests")
      assert [%RunCredential{name: "work-1"}] = entries(run)
    end

    test "is listed as it stands in a start run where it is closed", ctx do
      row = source!(ctx, seen!(ctx))
      set!(ChangeRequest, row.id, state: :closed, ended_at: ~U[2026-11-21 09:00:00.000000Z])
      queued = queued!(ctx, nil)
      set!(DispatchRun, queued.id, stage_id: nil)

      Apiary.StagesFixtures.update_work_item!(ctx.work_item.id,
        stage_id: nil,
        stage_state: nil,
        state: :exploring
      )

      {run, documents} = documents!(ctx, queued)
      assert [%{"ref" => "#44", "why" => "source"}] = documents["change_requests"]
      assert [%RunCredential{name: "work-1"}] = entries(run)
    end

    for level <- [:read, :write] do
      test "is in the documents of a #{level} run of Explore, which shares its run", ctx do
        source!(ctx, seen!(ctx))
        Apiary.StagesFixtures.update_work_item!(ctx.work_item.id, stage_id: nil, stage_state: nil)

        {:ok, _work_item} =
          Stages.enter(Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)), @build, :test)

        queued = newest_run(Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)))
        assert Stages.explore_run?(queued)
        walk!(queued, unquote(level))
        {_run, documents} = documents!(ctx, queued)

        assert [%{"ref" => "#44", "why" => "source"}] = documents["change_requests"]
        assert documents["shared_run"] == true
        assert Stages.next_session_check(queued) == :ok

        assert {:session, %{session: 1, workflow: "plan-the-build"}} =
                 Stages.next_session(queued, %{session: 0, state: nil})
      end
    end

    test "is left out where a run opened it", ctx do
      row =
        Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          external_ref: "#44",
          write_path: "fix-total"
        )

      source!(ctx, row)
      {_run, documents} = documents!(ctx, queued!(ctx, nil))
      refute Map.has_key?(documents, "change_requests")
    end

    test "ends a run that writes where its write_path is on qory's branches", ctx do
      source!(ctx, seen!(ctx, write_path: "qory/wi_0000000000000000"))
      refused!(ctx, queued!(ctx, nil))
    end

    test "ends a run that writes where its write_path is its collection's default_ref, and is listed in one that pushes nothing",
         ctx do
      source!(ctx, seen!(ctx))
      set!(Collection, ctx.shop.id, default_ref: "fix-total")
      refused!(ctx, queued!(ctx, nil))
      # The refused run stopped its process, which goes on for a start that came later.
      again = queued!(ctx, nil, :read, since: DateTime.utc_now())
      {_run, documents} = documents!(ctx, again)
      assert [%{"write_path" => "fix-total", "why" => "source"}] = documents["change_requests"]
    end

    test "is pushed to where its collection has another default_ref, or none known", ctx do
      row = source!(ctx, seen!(ctx))
      refute WritableChanges.writes_default_ref?(row)
      set!(Collection, ctx.shop.id, default_ref: "main")
      refute WritableChanges.writes_default_ref?(row)
      {_run, documents} = documents!(ctx, queued!(ctx, nil))
      assert [%{"write_path" => "fix-total"}] = documents["change_requests"]
    end

    test "ends a run that writes where it is closed, and says so", ctx do
      row = source!(ctx, seen!(ctx))
      set!(ChangeRequest, row.id, state: :closed, ended_at: ~U[2026-11-21 09:00:00.000000Z])
      queued = queued!(ctx, nil)
      refused!(ctx, queued)

      ended = Repo.get!(DispatchRun, queued.id)
      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      assert StopCause.text(ended, work_item) == "Qory can't change this pull request."
    end
  end

  describe "the change request a run names" do
    test "is never another organisation's", ctx do
      %{scope: other} = sign_up_fixture()

      row =
        seen_change_request_fixture(other.organisation.id, adapter_id: ctx.connection.adapter_id)

      assert_raise Ecto.ConstraintError, ~r/dispatch_runs_named_change_request_id_fkey/, fn ->
        queued!(ctx, row)
      end
    end

    test "is none once it is deleted", ctx do
      row = seen!(ctx)
      queued = queued!(ctx, row)
      Repo.delete!(row)
      assert Repo.get!(DispatchRun, queued.id).named_change_request_id == nil
    end

    test "is the run's change request once the two are one, which its claim refuses", ctx do
      row = seen!(ctx)
      queued = queued!(ctx, row)

      opened =
        Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop"
        )

      assert ChangeRequests.addressed(opened.id, %{"url" => row.url, "ref" => "#44"}) ==
               {:folded, opened.id}

      assert Repo.get!(DispatchRun, queued.id).named_change_request_id == opened.id
      refused!(ctx, queued)
    end

    test "is in no document by a link alone", ctx do
      row = seen!(ctx)

      Repo.insert!(%Link{
        organisation_id: ctx.work_item.organisation_id,
        workspace_id: ctx.work_item.workspace_id,
        work_item_id: ctx.work_item.id,
        change_request_id: row.id,
        evidence: :key
      })

      {_run, documents} = documents!(ctx, queued!(ctx, nil))
      refute Map.has_key?(documents, "change_requests")
    end

    test "gets no entry of an adapter's feed and no version, when its run ends", ctx do
      row = seen!(ctx)
      queued = queued!(ctx, row)
      {run, _documents} = documents!(ctx, queued)
      before = Repo.get!(ChangeRequest, row.id)

      run
      |> Ecto.Changeset.change(state: "completed", exit_state: "completed")
      |> Repo.update!()

      ended = Repo.get!(DispatchRun, queued.id) |> ended!()

      {:ok, _settled} =
        Repo.transact(fn -> {:ok, Apiary.Dispatches.Settle.settle_locked(ended)} end)

      Apiary.Artifacts.Handover.sync(ctx.work_item.id)

      adapter = Repo.get!(Node, ctx.connection.adapter_id)
      assert for(%{kind: "change_request"} = entry <- Feed.entries(adapter), do: entry) == []

      assert Repo.all(from v in Apiary.Artifacts.Version, where: v.change_request_id == ^row.id) ==
               []

      assert Repo.get!(ChangeRequest, row.id) == before
      assert newest_run(ctx.work_item).id == queued.id
    end
  end

  describe "the further repositories of the run's target" do
    test "are in the documents to read, and get no credential entry", ctx do
      target =
        Apiary.Runs.Target.id_of(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          WorkItem.target(Repo.get!(WorkItem, ctx.work_item.id))
        )

      set!(Apiary.Runs.Target, target, further_repositories: ["acme/web"])
      {run, documents} = documents!(ctx, queued!(ctx, nil))

      assert documents["read_targets"] == [
               %{
                 "collection" => "R_web",
                 "address" => %{"system" => "forge.example.com", "path" => "acme/web"}
               }
             ]

      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())

      assert [%{name: "push-1"} = push, %{name: "work-1"} = work] = entries(run)

      for entry <- [push, work],
          do: assert([%{"external_ref" => "R_shop"}] = entry.resources)
    end
  end

  describe "a group run" do
    # A work item of shop that the run's work item groups.
    defp member!(ctx) do
      member =
        work_item_fixture(ctx.scope,
          connection_id: ctx.connection.id,
          external_ref: "acme/shop#13",
          target_collection_external_ref: "R_shop"
        )

      group = Repo.get!(WorkItem, ctx.work_item.id)
      assert {:ok, _link} = Apiary.WorkItems.Group.add(ctx.scope, group, member.number)
      member
    end

    # The public id of the adapter `id`, as a grouped place's documents list it.
    defp adapter(id), do: Repo.get!(Node, id).public_id

    # Sets the targets of `member` to its target rows of `targets`, the adapter and
    # collection ref of each, in order.
    defp targets!(ctx, member, targets) do
      rows =
        for {adapter_id, ref, path} <- targets do
          target = %{
            adapter_id: adapter_id,
            collection_external_ref: ref,
            system: "forge.example.com",
            path: path
          }

          id = Apiary.Runs.Target.id_of(ctx.scope.organisation.id, ctx.scope.workspace.id, target)
          {Repo.get!(Apiary.Runs.Target, id), "a change here"}
        end

      {:ok, _member} = Apiary.WorkItems.WorkItemTarget.set(Repo.get!(WorkItem, member.id), rows)
      Enum.map(rows, fn {target, _why} -> target end)
    end

    test "writes the place of a grouped work item with no change request", ctx do
      member = member!(ctx)
      queued = queued!(ctx, nil)
      {run, documents} = documents!(ctx, queued)
      place = "qory/" <> member.place_name

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_shop",
                 "write_path" => place,
                 "why" => "grouped",
                 "adapter" => adapter(ctx.connection.adapter_id)
               }
             ]

      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())

      branch = "refs/heads/qory/" <> ctx.work_item.place_name
      assert [%RunCredential{name: "push-1"} = push, _work] = entries(run)
      assert refs(push) == [[branch, "refs/heads/" <> place]]

      work_place = WritePlace.work_place(member, WorkItem.target(member))
      assert %{collection: "R_shop", path: ^place} = work_place
      assert WritePlace.holder(ctx.scope.organisation.id, [work_place], nil).id == queued.id

      name = RunCredentials.folder_name(%{collection: "R_shop", ref: place})

      id =
        Apiary.Runs.Target.id_of(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          WorkItem.target(member)
        )

      assert [%{name: ^name, collection: "R_shop", target_id: ^id}] =
               WritableChanges.folders(Repo.get!(DispatchRun, queued.id))

      # Documents stored before they listed the adapter read the run's work item's.
      before =
        update_in(documents["change_requests"], fn changes ->
          Enum.map(changes, &Map.delete(&1, "adapter"))
        end)

      set!(Run, run.id, run_documents: Jason.encode!(before))

      assert [%{name: ^name, collection: "R_shop", target_id: ^id}] =
               WritableChanges.folders(Repo.get!(DispatchRun, queued.id))
    end

    test "writes a grouped work item's change request, with its fallback place", ctx do
      member = member!(ctx)
      row = seen!(ctx)

      set!(WorkItem, member.id, source_change_request_id: row.id, item_id: nil, external_ref: nil)

      {run, documents} = documents!(ctx, queued!(ctx, nil))

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_shop",
                 "ref" => "#44",
                 "write_path" => "fix-total",
                 "why" => "grouped",
                 "adapter" => adapter(ctx.connection.adapter_id)
               }
             ]

      assert {:ok, _} = JSV.validate(documents, validator())
      branch = "refs/heads/qory/" <> ctx.work_item.place_name
      name = RunCredentials.folder_name(%{collection: "R_shop", ref: "#44"})
      assert [%RunCredential{name: "push-1"} = push, _work] = entries(run)
      assert refs(push) == [[branch, "refs/heads/fix-total", branch <> "-" <> name]]
    end

    test "and the grouped work item's later runs list what it pushed to its place", ctx do
      member = member!(ctx)
      {run, _documents} = documents!(ctx, queued!(ctx, nil))
      place = "qory/" <> member.place_name
      commit = String.duplicate("a", 40)

      Repo.insert!(%PushedCommit{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: run.id,
        sequence: 1,
        collection: "R_shop",
        write_path: place,
        system: "forge.example.com",
        path: "acme/shop",
        commit: commit,
        at: DateTime.utc_now()
      })

      later = %Run{id: Ecto.UUID.generate(), number: run.number + 1}

      # The grouped work item's next run.
      assert [%{write_path: ^place, commit: ^commit}] =
               PushedCommit.for_run(Repo.get!(WorkItem, member.id), later)
    end

    test "writes a grouped work item's place once its change request is accepted", ctx do
      member = member!(ctx)
      row = seen!(ctx)
      set!(WorkItem, member.id, source_change_request_id: row.id, item_id: nil, external_ref: nil)
      set!(ChangeRequest, row.id, state: :accepted, ended_at: DateTime.utc_now())

      {run, documents} = documents!(ctx, queued!(ctx, nil))
      place = "qory/" <> member.place_name

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_shop",
                 "write_path" => place,
                 "why" => "grouped",
                 "adapter" => adapter(ctx.connection.adapter_id)
               }
             ]

      assert [%RunCredential{name: "push-1"} = push, _work] = entries(run)

      assert refs(push) == [
               ["refs/heads/qory/" <> ctx.work_item.place_name, "refs/heads/" <> place]
             ]
    end

    test "writes a grouped work item's place in each of its targets", ctx do
      member = member!(ctx)

      [shop, web] =
        targets!(ctx, member, [
          {ctx.connection.adapter_id, "R_shop", "acme/shop"},
          {ctx.connection.adapter_id, "R_web", "acme/web"}
        ])

      {run, documents} = documents!(ctx, queued!(ctx, nil))
      place = "qory/" <> member.place_name
      adapter = adapter(ctx.connection.adapter_id)

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_shop",
                 "write_path" => place,
                 "why" => "grouped",
                 "adapter" => adapter
               },
               %{
                 "collection" => "R_web",
                 "write_path" => place,
                 "why" => "grouped",
                 "adapter" => adapter
               }
             ]

      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())

      branch = "refs/heads/qory/" <> ctx.work_item.place_name
      assert [push, other_push, _work, _other_work] = entries(run)
      assert refs(push) == [[branch, "refs/heads/" <> place]]
      assert refs(other_push) == [["refs/heads/" <> place]]

      assert [
               %{collection: "R_shop", target_id: shop_id},
               %{collection: "R_web", target_id: web_id}
             ] =
               WritableChanges.folders(Repo.get!(DispatchRun, run.dispatch_run_id))

      assert {shop_id, web_id} == {shop.id, web.id}
    end

    test "writes the change request that a run of the grouped work item opened in a target",
         ctx do
      member = member!(ctx)

      targets!(ctx, member, [
        {ctx.connection.adapter_id, "R_shop", "acme/shop"},
        {ctx.connection.adapter_id, "R_web", "acme/web"}
      ])

      change_request_fixture(member,
        adapter_id: ctx.connection.adapter_id,
        collection: "R_web",
        path: "acme/web",
        external_ref: "#7",
        write_path: "qory/web-fix"
      )

      {_run, documents} = documents!(ctx, queued!(ctx, nil))
      adapter = adapter(ctx.connection.adapter_id)

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_shop",
                 "write_path" => "qory/" <> member.place_name,
                 "why" => "grouped",
                 "adapter" => adapter
               },
               %{
                 "collection" => "R_web",
                 "ref" => "#7",
                 "write_path" => "qory/web-fix",
                 "why" => "grouped",
                 "adapter" => adapter
               }
             ]

      assert DocumentsCheck.check(documents) == :ok
      assert {:ok, _} = JSV.validate(documents, validator())
    end

    test "writes a grouped work item's place in a target of another adapter, with its adapter",
         ctx do
      other = ticket_connection_fixture(ctx.scope)
      set!(Node, other.adapter_id, source_apply: @apply, targets: true)
      collection!(ctx.scope, other, "R_web", "acme/web")
      member = member!(ctx)
      [web] = targets!(ctx, member, [{other.adapter_id, "R_web", "acme/web"}])
      {run, documents} = documents!(ctx, queued!(ctx, nil))
      place = "qory/" <> member.place_name

      assert documents["change_requests"] == [
               %{
                 "collection" => "R_web",
                 "write_path" => place,
                 "why" => "grouped",
                 "adapter" => adapter(other.adapter_id)
               }
             ]

      assert [push, other_push, _work, other_work] = entries(run)
      assert refs(push) == [["refs/heads/qory/" <> ctx.work_item.place_name]]
      assert refs(other_push) == [["refs/heads/" <> place]]
      assert other_push.connection_id == other.id and other_work.connection_id == other.id

      web_id = web.id

      assert [%{collection: "R_web", target_id: ^web_id}] =
               WritableChanges.folders(Repo.get!(DispatchRun, run.dispatch_run_id))

      # The run configuration lists the entries in this order, and Forager's schema takes it.
      {:ok, members} = ComposedConfiguration.members(run)

      assert {:composed, bytes, _image} =
               ComposedConfiguration.shape(nil, nil, false, false, members)

      names = for entry <- Jason.decode!(bytes)["credentials"], do: entry["name"]
      assert names -- ["registry"] == ["work-1", "push-1", "work-2", "push-2"]
      assert Apiary.Policy.Schema.validate(bytes) == :ok
    end

    test "lists no grouped place where it does not push", ctx do
      member!(ctx)
      {_run, documents} = documents!(ctx, queued!(ctx, nil, :read))
      refute Map.has_key?(documents, "change_requests")
    end
  end
end

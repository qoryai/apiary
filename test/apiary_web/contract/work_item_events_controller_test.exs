defmodule ApiaryWeb.Contract.WorkItemEventsControllerTest do
  # `POST /v1/work-item-events`, an adapter's event, through
  # `ApiaryWeb.Contract.AdapterRequest`: every body of the contract's `work-item-events/`
  # and `closed/work-item-events-*` fixtures, each a signed 204 that keeps its record;
  # every body of `invalid/work-item-events-*` and
  # `refused-by-apiary/work-item-events-*`, each a 400; the answers in the
  # contract's order; the signed 204 that changes nothing; and what an event does to its
  # change request.
  #
  # The contract's clock is pinned to one second for each test (`pin_clock/0`), so two
  # bodies sent "at the same time" have the same `time`, and a second ticking over between
  # the test and the server moves nothing. Not async: the clock and the edition's stub are
  # the application's environment.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query
  import Apiary.ContractFixtures, only: [signed_post: 5, signed_answer?: 1, unsigned_answer?: 1]
  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SourcesFixtures, only: [key_scope: 1]

  import Apiary.WorkItemsFixtures,
    only: [work_item_fixture: 2, source_collection_fixture: 3, source_item_fixture: 2]

  alias Apiary.{ChangeRequests, Edition, EditionStubs, Repo, WorkItems}
  alias Apiary.Adapters.{Collection, Connection, Connections}
  alias Apiary.Artifacts.Version
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Links}
  alias Apiary.Facts.Fact
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :factory

  @fixtures Path.expand("../../fixtures/integration-contract/adapter", __DIR__)
  @target "/v1/work-item-events"
  @invalid %{"error" => "invalid_request"}
  @forbidden %{"error" => "forbidden"}
  @collection "R_1001"
  @ref "34"
  # The version ids and the work item id that the contract's bodies have.
  @first "av_7k2m9q4v1x8z3c5d"
  @newer "av_8n3p0r5w2y9a4d6e"
  @case "wi_8Kq2mZ4vX1"

  # The edition narrows the rights of an adapter's key: its role reports no event.
  defmodule NoReport do
    @moduledoc false
    def check(_scope, :"work_item_event.report", _subject), do: {:error, :forbidden}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  # An adapter whose description lists the contract's kinds, connected, with the collection
  # that the contract's bodies name linked to the workspace and one open item in it; a work
  # item taken in from the adapter; and an open change request of it at that collection,
  # with the ref of the contract's bodies and two versions sent there.
  setup do
    pin_clock()
    %{scope: scope} = sign_up_fixture()
    %{adapter: adapter, access_key: key, pair: pair} = connectable_adapter_fixture()
    adapter = describe_source(adapter, "example-source-events.json")
    {connection, _nonce} = connection_fixture(scope, adapter, :connected)
    collection = source_collection_fixture(scope, connection, %{external_ref: @collection})
    source_item_fixture(scope, collection: collection, external_ref: "R_1001#1", key: "#1")
    work_item = work_item_fixture(scope, connection_id: connection.id)

    change_request =
      change_request_fixture(work_item,
        adapter_id: adapter.id,
        collection: @collection,
        external_ref: @ref
      )

    artifact = artifact_fixture(work_item, "pull-request", "t-1")

    [first, newer] =
      for number <- 1..2 do
        version_fixture(artifact, number,
          delivery: :delivered,
          delivery_adapter_id: adapter.id,
          delivery_collection_ref: @collection,
          change_request_id: change_request.id
        )
      end

    %{
      scope: scope,
      adapter: adapter,
      key: key,
      seed: pair.secret,
      connection: connection,
      collection: collection,
      work_item: work_item,
      change_request: change_request,
      artifact: artifact,
      ids: %{@first => first.public_id, @newer => newer.public_id, @case => work_item.public_id}
    }
  end

  defp raw(path), do: @fixtures |> Path.join(path) |> File.read!()
  defp fixture(path), do: path |> raw() |> Jason.decode!()

  defp fixtures(pattern) do
    @fixtures
    |> Path.join(pattern)
    |> Path.wildcard()
    |> Enum.map(&Path.relative_to(&1, @fixtures))
    |> Enum.sort()
  end

  defp pin_clock do
    now = System.os_time(:second)
    Application.put_env(:apiary, :contract_now, fn -> now end)
    on_exit(fn -> Application.delete_env(:apiary, :contract_now) end)
  end

  defp now_time(offset),
    do: (SignedRequest.now() + offset) |> DateTime.from_unix!() |> DateTime.to_iso8601()

  # The contract's body `path` as the adapter sends it `offset` seconds from now, with the
  # ids that Qory Apiary gave and the setup's ref in place of the contract's, and `changes`
  # merged in.
  defp body(ctx, path, offset \\ 0, changes \\ %{}) do
    path
    |> fixture()
    |> Map.put("time", now_time(offset))
    |> Map.new(fn
      {member, id} when member in ~w(change_request_id work_item_id) ->
        {member, Map.fetch!(ctx.ids, id)}

      {"change_ref", ref} ->
        {"change_ref", %{ref | "ref" => @ref}}

      other ->
        other
    end)
    |> Map.merge(changes)
  end

  defp send_post(ctx, body, opts \\ []) do
    signed_post(
      build_conn(),
      Keyword.get(opts, :key_id, ctx.key.key_id),
      Keyword.get(opts, :seed, ctx.seed),
      body,
      target: @target,
      content_type: "application/json",
      delivery: nil
    )
  end

  defp no_content!(conn, label \\ "the answer") do
    assert conn.status == 204, label
    assert conn.resp_body == ""
    assert signed_answer?(conn)
    conn
  end

  defp accept!(ctx, path, offset \\ 0, changes \\ %{}),
    do: ctx |> send_post(body(ctx, path, offset, changes)) |> no_content!(path)

  defp facts, do: Repo.all(from f in Fact, order_by: [f.kind, f.key])
  defp fact(kind), do: Repo.one(from f in Fact, where: f.kind == ^kind)
  defp row(ctx), do: Repo.get!(ChangeRequest, ctx.change_request.id)

  # The tables as the setup left them, between two bodies of one test.
  defp reset(ctx) do
    Repo.delete_all(Fact)

    Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.change_request.id),
      set: [state: :open, ended_at: nil, handed_over_reported: false]
    )
  end

  # The `open` body that the contract has for the `cleared` body `path`.
  defp open_of("work-item-events/change-conflicted-cleared-newer-version.json"),
    do: "work-item-events/change-conflicted.json"

  defp open_of(path), do: String.replace_suffix(path, "-cleared.json", ".json")

  describe "the contract's bodies" do
    test "each of work-item-events/ and closed/ is a signed 204 that keeps its record", ctx do
      paths = fixtures("work-item-events/*.json") ++ fixtures("closed/work-item-events-*.json")
      assert length(paths) == 30

      for {path, index} <- Enum.with_index(paths) do
        reset(ctx)
        written = body(ctx, path)

        # A `cleared` body ends the `open` one of its key, sent before it, each at a time
        # that no other body of this test has.
        if written["state"] == "cleared", do: accept!(ctx, open_of(path), -10 - index)
        ctx |> send_post(written) |> no_content!(path)

        assert [%Fact{} = kept] = facts(), path
        assert kept.adapter_id == ctx.adapter.id
        assert {kept.kind, kept.key} == {written["kind"], written["key"]}, path
        assert Atom.to_string(kept.state) == written["state"], path
        assert kept.summary == written["summary"], path

        assert DateTime.to_iso8601(DateTime.truncate(kept.reported_at, :second)) ==
                 written["time"]

        assert {kept.comment_author_name, kept.comment_text, kept.comment_url} ==
                 {written["comment"]["author_name"], written["comment"]["text"],
                  written["comment"]["url"]},
               path

        subject = {kept.change_request_id, kept.work_item_id, kept.collection_id}

        cond do
          written["collection_ref"] -> assert subject == {nil, nil, ctx.collection.id}, path
          written["work_item_id"] -> assert subject == {nil, ctx.work_item.id, nil}, path
          true -> assert subject == {ctx.change_request.id, ctx.work_item.id, nil}, path
        end
      end
    end

    test "each of invalid/ is 400 invalid_request, signed, as written, and keeps nothing", ctx do
      paths = fixtures("invalid/work-item-events-*.json")
      assert length(paths) == 101

      # The contract's time is far from the clock: the body's 400 comes before the time's 401.
      for path <- paths do
        conn = send_post(ctx, raw(path))
        assert json_response(conn, 400) == @invalid, path
        assert signed_answer?(conn), path
      end

      assert facts() == []
    end

    test "a ticket.change_linked event is read with its url, which must_understand may list",
         ctx do
      path = "work-item-events/ticket-change-linked.json"
      written = body(ctx, path, 0, %{"must_understand" => ["/url"]})

      assert {:ok, %{url: "https://code.example.com/acme/shop/pull/34"} = event} =
               Apiary.Facts.read(written)

      assert event.subject == {:work_item, ctx.work_item.public_id}

      # Every other kind has no url.
      assert {:ok, %{url: nil}} =
               Apiary.Facts.read(body(ctx, "work-item-events/case-replied.json"))

      ctx |> send_post(written) |> no_content!(path)
      assert [%Fact{kind: "ticket.change_linked", work_item_id: id}] = facts()
      assert id == ctx.work_item.id
    end

    test "a ticket.change_linked record keeps its url, and every other record has none", ctx do
      path = "work-item-events/ticket-change-linked.json"
      url = "https://code.example.com/acme/shop/pull/34"

      accept!(ctx, path, -20)
      assert [%Fact{kind: "ticket.change_linked", state: :open, url: ^url} = kept] = facts()

      # A repeat, and an older event with another url, change nothing.
      accept!(ctx, path, -19)
      accept!(ctx, path, -30, %{"state" => "cleared", "url" => "https://code.example.com/p/1"})
      assert facts() == [kept]

      # A later event that changes the record replaces the url with its own.
      accept!(ctx, "work-item-events/ticket-change-linked-cleared.json", -10, %{
        "url" => "https://code.example.com/acme/shop/pull/35"
      })

      assert [%Fact{state: :cleared, url: "https://code.example.com/acme/shop/pull/35"}] =
               facts()

      accept!(ctx, "work-item-events/case-replied.json")
      accept!(ctx, "work-item-events/change-conflicted.json")
      assert [nil, nil] = for(f <- facts(), f.kind != "ticket.change_linked", do: f.url)
    end

    test "a handled record stays handled on a repeat, and not once it opens again", ctx do
      path = "work-item-events/change-conflicted.json"
      accept!(ctx, path, -20)
      handled_at = ~U[2026-12-01 10:00:00.000000Z]
      Repo.update_all(Fact, set: [handled_at: handled_at])

      accept!(ctx, path, -15)
      assert [%Fact{state: :open, handled_at: ^handled_at}] = facts()

      accept!(ctx, "work-item-events/change-conflicted-cleared.json", -10)
      accept!(ctx, path, -5)
      assert [%Fact{state: :open, handled_at: nil}] = facts()
    end

    test "a comment that a member ran another round on keeps the mark until it opens again",
         ctx do
      path = "work-item-events/change-review-commented.json"
      accept!(ctx, path, -20)
      acted_at = ~U[2026-12-01 10:00:00.000000Z]
      Repo.update_all(Fact, set: [acted_at: acted_at, acted_work_item_id: ctx.work_item.id])

      accept!(ctx, path, -15)
      assert [%Fact{state: :open, acted_at: ^acted_at}] = facts()

      # A comment is cleared only with its change request's close or accept.
      Repo.update_all(Fact, set: [state: :cleared])
      assert [%Fact{state: :cleared, acted_at: ^acted_at}] = facts()
      accept!(ctx, path, -5)

      assert [%Fact{state: :open, acted_at: nil, acted_by_id: nil, acted_work_item_id: nil}] =
               facts()
    end

    test "a ticket.change_linked url past 2,048 characters is no event", ctx do
      path = "work-item-events/ticket-change-linked.json"
      fits = "https://code.example.com/" <> String.duplicate("a", 2023)

      assert {:ok, %{url: ^fits}} = Apiary.Facts.read(body(ctx, path, 0, %{"url" => fits}))
      assert Apiary.Facts.read(body(ctx, path, 0, %{"url" => fits <> "a"})) == :error

      accept!(ctx, path, 0, %{"url" => fits})
      assert [%Fact{url: ^fits}] = facts()
    end

    test "a member twice is 400, and so is a kind that the description does not list", ctx do
      conn =
        send_post(ctx, raw("refused-by-apiary/work-item-events-repeated-member.json"))

      assert json_response(conn, 400) == @invalid
      assert signed_answer?(conn)

      written = body(ctx, "refused-by-apiary/work-item-events-kind-not-declared.json")
      conn = send_post(ctx, written)
      assert json_response(conn, 400) == @invalid
      assert signed_answer?(conn)
      assert facts() == []
    end

    test "a kind member.start is 400, also where the description lists it", ctx do
      kinds = [%{"kind" => "member.start", "label" => "Started"} | ctx.adapter.event_kinds]

      Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^ctx.adapter.id),
        set: [event_kinds: kinds]
      )

      changes = %{"kind" => "member.start"}
      conn = send_post(ctx, body(ctx, "work-item-events/case-replied.json", 0, changes))
      assert json_response(conn, 400) == @invalid
      assert facts() == []
    end
  end

  describe "the order of the answers" do
    test "the body's 400, then the time's 401, unsigned", ctx do
      Edition.put_test_stub(NoReport)
      late = body(ctx, "work-item-events/change-conflicted.json", -301)

      conn = send_post(ctx, Map.delete(late, "key"))
      assert json_response(conn, 400) == @invalid

      conn = send_post(ctx, late)
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert unsigned_answer?(conn)
    end

    test "403 forbidden before any subject, collection or kind", ctx do
      Edition.put_test_stub(NoReport)

      for {path, changes} <- [
            {"work-item-events/change-conflicted.json", %{}},
            {"work-item-events/change-base-failed.json", %{"collection_ref" => "NEVER"}},
            {"work-item-events/case-replied.json", %{"kind" => "case.escalated"}}
          ] do
        conn = send_post(ctx, body(ctx, path, 0, changes))
        assert json_response(conn, 403) == @forbidden, path
        assert signed_answer?(conn)
      end

      assert facts() == []
    end

    test "a collection_ref's 409s, in the order of the items, before the kind's 400", ctx do
      # A kind that the description does not list: the collection's answer still comes first.
      event = fn ref, offset ->
        body(ctx, "work-item-events/case-replied.json", offset, %{"collection_ref" => ref})
        |> Map.drop(["work_item_id"])
        |> Map.put("kind", "case.escalated")
      end

      refusal = fn name -> fixture("refusal/#{name}.json") end

      unlinked =
        source_collection_fixture(ctx.scope, ctx.connection, %{
          external_ref: "UNLINKED",
          workspace_id: nil
        })

      for {ref, offset} <- [{unlinked.external_ref, 0}, {"NEVER", 1}] do
        conn = send_post(ctx, event.(ref, offset))
        assert json_response(conn, 409) == refusal.("collection-not-linked"), ref
        assert signed_answer?(conn)
      end

      # The linked collection passes, and the kind is refused.
      conn = send_post(ctx, event.(@collection, 2))
      assert json_response(conn, 400) == @invalid
      assert signed_answer?(conn)

      Edition.put_test_stub(EditionStubs.OutOfUse)
      Process.put(:out_of_use, [ctx.scope.organisation.id])
      conn = send_post(ctx, event.(@collection, 3))
      assert json_response(conn, 409) == refusal.("connection-suspended")
      assert signed_answer?(conn)

      {:ok, _} = Connections.end_connection(key_scope(ctx.key), ctx.connection.public_id)
      conn = send_post(ctx, event.(@collection, 4))
      assert json_response(conn, 409) == refusal.("connection-ended")
      assert signed_answer?(conn)
      assert facts() == []
    end

    test "no 409 for a change request or a work item of an organisation that is out of use or whose connection ended: a 204 that changes nothing",
         ctx do
      paths = [
        "work-item-events/change-conflicted.json",
        "work-item-events/change-checks-running.json",
        "work-item-events/case-replied.json"
      ]

      Edition.put_test_stub(EditionStubs.OutOfUse)
      Process.put(:out_of_use, [ctx.scope.organisation.id])
      for path <- paths, do: accept!(ctx, path, -20)
      assert facts() == []

      # In use again, each is kept.
      Process.put(:out_of_use, [])
      for path <- paths, do: accept!(ctx, path, -10)
      assert length(facts()) == 3
      kept = facts()

      {:ok, _} = Connections.end_connection(key_scope(ctx.key), ctx.connection.public_id)

      for path <- paths,
          do: accept!(ctx, path, 0, %{"state" => "cleared", "summary" => "It ended."})

      assert facts() == kept
    end

    test "the kind's 400 before the 204 of a subject that is not held", ctx do
      for {path, changes} <- [
            {"work-item-events/change-conflicted.json",
             %{"change_request_id" => "av_0000000000000000"}},
            {"work-item-events/change-conflicted-change-ref.json",
             %{"change_ref" => %{"collection" => "NEVER", "ref" => "1"}}},
            {"work-item-events/case-replied.json", %{"work_item_id" => "wi_none"}}
          ] do
        written = body(ctx, path, 0, changes)

        conn = send_post(ctx, Map.put(written, "kind", "other.kind"))
        assert json_response(conn, 400) == @invalid, path
        assert signed_answer?(conn)

        ctx |> send_post(written) |> no_content!(path)
      end

      assert facts() == []
    end

    test "an adapter whose description lists no kind is refused every kind", ctx do
      describe_source(ctx.adapter, "acme-tracker.json")

      conn = send_post(ctx, body(ctx, "work-item-events/case-replied.json"))
      assert json_response(conn, 400) == @invalid
      assert facts() == []
    end
  end

  describe "a signed 204 that changes nothing" do
    test "a repeat, an older time, the same time, and a cleared with no open", ctx do
      path = "work-item-events/change-conflicted.json"
      cleared = "work-item-events/change-conflicted-cleared.json"

      accept!(ctx, cleared, -30)
      assert facts() == []

      accept!(ctx, path, -20)
      [kept] = facts()

      # The stored state again, later; the other state, older and at the same time.
      accept!(ctx, path, -10, %{"summary" => "Said again."})
      accept!(ctx, cleared, -25)
      accept!(ctx, cleared, -20)
      assert facts() == [kept]

      accept!(ctx, cleared, -5)
      assert [%Fact{state: :cleared, id: id}] = facts()
      assert id == kept.id

      # An open event that is older than the cleared one does not open the record again.
      accept!(ctx, path, -6, %{"summary" => "Late."})
      assert [%Fact{state: :cleared}] = facts()

      accept!(ctx, path, -4)
      assert [%Fact{state: :open, id: ^id}] = facts()
    end

    test "a version of no change request, another collection, another adapter's version", ctx do
      artifact = artifact_fixture(ctx.work_item, "pull-request", "t-2")
      other = connectable_adapter_fixture().adapter

      no_row =
        version_fixture(artifact, 1,
          delivery: :sent,
          delivery_adapter_id: ctx.adapter.id,
          delivery_collection_ref: @collection
        )

      of_other =
        version_fixture(artifact, 2,
          delivery: :sent,
          delivery_adapter_id: other.id,
          delivery_collection_ref: @collection,
          change_request_id: ctx.change_request.id
        )

      path = "work-item-events/change-conflicted.json"
      accept!(ctx, path, 0, %{"change_request_id" => no_row.public_id})
      accept!(ctx, path, 1, %{"change_request_id" => of_other.public_id})
      accept!(ctx, path, 2, %{"target" => %{"collection" => "R_other"}})
      assert facts() == []
    end

    test "a change_ref with no change request, and another adapter's change request", ctx do
      path = "work-item-events/change-conflicted-change-ref.json"
      other = connectable_adapter_fixture().adapter

      accept!(ctx, path, 0, %{"change_ref" => %{"collection" => @collection, "ref" => "35"}})
      assert facts() == []

      Repo.update_all(ChangeRequest, set: [adapter_id: other.id])
      accept!(ctx, path, 1)
      assert facts() == []
    end

    test "a change_ref whose collection no workspace links, with its change request held", ctx do
      path = "work-item-events/change-conflicted-change-ref.json"
      linked = from c in Collection, where: c.id == ^ctx.collection.id

      Repo.update_all(linked, set: [workspace_id: nil])
      accept!(ctx, path, -3)
      assert facts() == []

      Repo.update_all(linked,
        set: [
          workspace_id: ctx.scope.workspace.id,
          ended_at: DateTime.utc_now(),
          ended_reason: :not_listed
        ]
      )

      accept!(ctx, path, -2)
      assert facts() == []

      # A live collection whose target the ref is links it too.
      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "TRK",
        target_collection_external_ref: @collection,
        target_system: "code.example.com",
        target_path: "acme/shop"
      })

      accept!(ctx, path, -1)
      assert [%Fact{change_request_id: id}] = facts()
      assert id == ctx.change_request.id
    end

    test "a change_ref of a collection that another organisation has now", ctx do
      seen =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "77"
        )

      # The collection moves to the other organisation, and both stay connected.
      Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
        set: [ended_at: DateTime.utc_now(), ended_reason: :not_listed]
      )

      there = scope_fixture()
      {connection, _nonce} = connection_fixture(there, ctx.adapter, :connected)
      source_collection_fixture(there, connection, %{external_ref: @collection})

      for {ref, offset} <- [{@ref, -2}, {seen.external_ref, -1}] do
        accept!(ctx, "work-item-events/change-conflicted-change-ref.json", offset, %{
          "kind" => "change.closed",
          "change_ref" => %{"collection" => @collection, "ref" => ref}
        })
      end

      assert facts() == []
      assert row(ctx).state == :open
      assert Repo.get!(ChangeRequest, seen.id).state == :open
    end

    test "a work item of another adapter, one undone, and one that is not held", ctx do
      path = "work-item-events/case-replied.json"
      theirs = work_item_fixture(ctx.scope, external_ref: "acme/shop#13")
      refute theirs.adapter_id == ctx.adapter.id

      accept!(ctx, path, 0, %{"work_item_id" => theirs.public_id})
      accept!(ctx, path, 1, %{"work_item_id" => "wi_none"})
      assert facts() == []

      Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
        set: [state: :undone]
      )

      accept!(ctx, path, 2)
      assert facts() == []
    end

    test "a collection_ref of a linked collection with no open item", ctx do
      Repo.update_all(from(i in Item, where: i.collection_id == ^ctx.collection.id),
        set: [state: :closed]
      )

      accept!(ctx, "work-item-events/change-base-failed.json")
      assert facts() == []
    end
  end

  describe "a cleared event of a subject with a record" do
    test "clears a collection's record once the collection has no open item or is not linked",
         ctx do
      base = "work-item-events/change-base-failed.json"
      cleared = %{"state" => "cleared"}
      place = from c in Collection, where: c.id == ^ctx.collection.id
      items = from i in Item, where: i.collection_id == ^ctx.collection.id

      # Each time differs: a body signed again at the same time is a repeat.
      for {{query, set, back}, at} <- [
            {{items, [state: :closed], [state: :open]}, -60},
            {{place, [workspace_id: nil], [workspace_id: ctx.scope.workspace.id]}, -40},
            {{place, [ended_at: DateTime.utc_now(), ended_reason: :not_listed],
              [ended_at: nil, ended_reason: nil]}, -20}
          ] do
        Repo.delete_all(Fact)
        accept!(ctx, base, at)
        Repo.update_all(query, set: set)

        # An open event of another key makes no record; the cleared one clears the first.
        conn = send_post(ctx, body(ctx, base, at + 1, %{"key" => "0f1e2d3c4b5a"}))

        if query == items,
          do: no_content!(conn),
          else: assert(json_response(conn, 409)["error"] == "collection_not_linked")

        accept!(ctx, base, at + 5, cleared)
        assert [%Fact{state: :cleared, key: "9a8b7c6d5e4f"}] = facts()
        Repo.update_all(query, set: back)
      end

      # With no record, a cleared event of a collection that is not linked is refused.
      Repo.delete_all(Fact)
      Repo.update_all(place, set: [workspace_id: nil])
      conn = send_post(ctx, body(ctx, base, -1, cleared))
      assert json_response(conn, 409)["error"] == "collection_not_linked"
    end

    test "clears a change request's record once its collection is not linked", ctx do
      path = "work-item-events/change-conflicted-change-ref.json"
      accept!(ctx, path, -10)

      Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
        set: [workspace_id: nil]
      )

      accept!(ctx, path, -9, %{"key" => "0f1e2d3c4b5a"})
      assert [%Fact{key: "3e2d1c0b9a8f/4c3b2a190807"}] = facts()
      accept!(ctx, path, -5, %{"state" => "cleared"})
      assert [%Fact{state: :cleared}] = facts()
    end
  end

  describe "the subject is the change request" do
    test "another version's id, and its change_ref, are the same record", ctx do
      accept!(ctx, "work-item-events/change-conflicted.json", -20)
      [%Fact{id: id}] = facts()

      accept!(ctx, "work-item-events/change-conflicted-cleared-newer-version.json", -10)
      assert [%Fact{id: ^id, state: :cleared}] = facts()

      accept!(ctx, "work-item-events/change-conflicted-change-ref.json", 0)
      assert [%Fact{id: ^id, state: :open}] = facts()
    end

    test "a change_ref is the change request that a run opened, by its reply's ref", ctx do
      accept!(ctx, "work-item-events/change-checks-running.json")

      assert [%Fact{kind: "change.checks_running"} = kept] = facts()
      assert kept.change_request_id == ctx.change_request.id
      assert kept.work_item_id == ctx.work_item.id
      assert kept.workspace_id == ctx.work_item.workspace_id
    end

    test "two change requests of one work item keep a record each for one kind and key", ctx do
      second =
        change_request_fixture(ctx.work_item,
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "35"
        )

      path = "work-item-events/change-conflicted-change-ref.json"
      accept!(ctx, path, 0)
      accept!(ctx, path, 1, %{"change_ref" => %{"collection" => @collection, "ref" => "35"}})

      assert facts() |> Enum.map(& &1.change_request_id) |> Enum.sort() ==
               Enum.sort([ctx.change_request.id, second.id])
    end
  end

  describe "what an event does to its change request" do
    test "accepted ends it at the event's time and clears its open records", ctx do
      accept!(ctx, "work-item-events/change-conflicted.json", -30)
      accept!(ctx, "work-item-events/change-checks-running.json", -29)
      written = body(ctx, "work-item-events/change-accepted.json", -20)
      ctx |> send_post(written) |> no_content!()

      assert %ChangeRequest{state: :accepted, ended_at: ended_at} = row(ctx)
      assert DateTime.to_iso8601(DateTime.truncate(ended_at, :second)) == written["time"]

      assert for(f <- facts(), do: {f.kind, f.state}) == [
               {"change.accepted", :open},
               {"change.checks_running", :cleared},
               {"change.conflicted", :cleared}
             ]

      # Accepted again with another key, and closed after it: the change request stays.
      accept!(ctx, "work-item-events/change-accepted.json", -10, %{"key" => "another"})
      accept!(ctx, "work-item-events/change-closed.json", -5)
      assert %ChangeRequest{state: :accepted, ended_at: ^ended_at} = row(ctx)

      # The end of that close changes its record alone.
      accept!(ctx, "work-item-events/change-closed-cleared.json", -3)
      assert fact("change.closed").state == :cleared
      assert %ChangeRequest{state: :accepted, ended_at: ^ended_at} = row(ctx)
    end

    test "closed ends it, and cleared opens it again; what the close cleared stays cleared",
         ctx do
      accept!(ctx, "work-item-events/change-conflicted.json", -30)
      accept!(ctx, "work-item-events/change-closed.json", -20)

      assert %ChangeRequest{state: :closed, ended_at: %DateTime{}} = row(ctx)
      assert fact("change.conflicted").state == :cleared
      assert fact("change.closed").state == :open

      accept!(ctx, "work-item-events/change-closed-cleared.json", -10)
      assert %ChangeRequest{state: :open, ended_at: nil} = row(ctx)
      assert fact("change.conflicted").state == :cleared
      assert fact("change.closed").state == :cleared

      # A close with another key closes it again, and a cleared with no open opens nothing.
      accept!(ctx, "work-item-events/change-closed.json", -8, %{"key" => "second"})
      accept!(ctx, "work-item-events/change-closed-cleared.json", -6, %{"key" => "third"})
      assert %ChangeRequest{state: :closed} = row(ctx)
    end

    test "accepted after closed: accepted, and the closed record is cleared", ctx do
      accept!(ctx, "work-item-events/change-closed.json", -20)
      accept!(ctx, "work-item-events/change-accepted.json", -10)

      assert %ChangeRequest{state: :accepted} = row(ctx)
      assert fact("change.closed").state == :cleared

      accept!(ctx, "work-item-events/change-closed-cleared.json", -5)
      assert %ChangeRequest{state: :accepted} = row(ctx)
    end

    test "handed_over sets what the adapter reported, and leaves each version's entry", ctx do
      versions = fn ->
        Repo.all(
          from v in Version,
            where: v.change_request_id == ^ctx.change_request.id,
            order_by: v.number,
            select: {v.delivery, v.delivery_seq, v.delivery_handed_over}
        )
      end

      before = versions.()
      feed = Repo.aggregate("adapter_feed", :count)

      accept!(ctx, "work-item-events/change-handed-over.json", -10)
      assert row(ctx).handed_over_reported
      accept!(ctx, "work-item-events/change-handed-over-cleared.json", 0)
      refute row(ctx).handed_over_reported

      assert versions.() == before
      assert Repo.aggregate("adapter_feed", :count) == feed
      assert row(ctx).state == :open
    end

    test "a record alone for the other kinds", ctx do
      for {path, offset} <- [
            {"work-item-events/change-conflicted.json", 0},
            {"work-item-events/change-out-of-date.json", 1},
            {"work-item-events/change-checks-failed.json", 2},
            {"work-item-events/change-checks-running.json", 3},
            {"work-item-events/change-review-commented.json", 4}
          ] do
        accept!(ctx, path, offset)
      end

      assert length(facts()) == 5

      assert %ChangeRequest{state: :open, ended_at: nil, handed_over_reported: false} =
               row(ctx)
    end
  end

  describe "what the records of every key say" do
    test "handed over while any key's record is open: a late cleared of an older key keeps it",
         ctx do
      open = "work-item-events/change-handed-over.json"
      cleared = "work-item-events/change-handed-over-cleared.json"

      accept!(ctx, open, -30, %{"key" => "k1"})
      accept!(ctx, open, -20, %{"key" => "k2"})
      accept!(ctx, cleared, -10, %{"key" => "k1"})
      assert row(ctx).handed_over_reported

      accept!(ctx, cleared, -5, %{"key" => "k2"})
      refute row(ctx).handed_over_reported
    end

    test "a close, and an accept, end what the adapter reported; a later report sets it again",
         ctx do
      open = "work-item-events/change-handed-over.json"

      accept!(ctx, open, -30)
      assert row(ctx).handed_over_reported

      accept!(ctx, "work-item-events/change-closed.json", -25)
      refute row(ctx).handed_over_reported
      assert fact("change.handed_over").state == :cleared

      accept!(ctx, "work-item-events/change-closed-cleared.json", -20)
      accept!(ctx, open, -15)
      assert row(ctx).handed_over_reported

      accept!(ctx, "work-item-events/change-accepted.json", -10)
      refute row(ctx).handed_over_reported
      assert fact("change.handed_over").state == :cleared
    end

    test "opened again only once no close is open, whichever key each has", ctx do
      open = "work-item-events/change-closed.json"
      cleared = "work-item-events/change-closed-cleared.json"

      accept!(ctx, open, -30, %{"key" => "k1"})
      accept!(ctx, open, -25, %{"key" => "k2"})
      assert for(f <- facts(), do: {f.key, f.state}) == [{"k1", :open}, {"k2", :open}]

      accept!(ctx, cleared, -20, %{"key" => "k1"})
      assert %ChangeRequest{state: :closed} = row(ctx)

      accept!(ctx, cleared, -15, %{"key" => "k2"})
      assert %ChangeRequest{state: :open, ended_at: nil} = row(ctx)
    end
  end

  describe "the failed checks" do
    @checks_failed "work-item-events/change-checks-failed.json"
    @checks [
      %{"name" => "test", "log" => "prices_test: the total is 1250, want 1200\n"},
      %{"name" => "links"}
    ]

    # What the record of `kind` stores, which no read of a whole record loads.
    defp stored do
      Repo.one(from f in Fact, where: f.kind == "change.checks_failed", select: f.failed_checks)
    end

    test "are stored with the open event, and are nil for an event without them", ctx do
      # A member that the schema does not define is not kept.
      checks = List.update_at(@checks, 1, &Map.put(&1, "acme_member", "x"))
      accept!(ctx, @checks_failed, -20, %{"failed_checks" => checks})
      assert stored() == @checks

      assert [%Fact{failed_checks: nil}] = facts()
      refute inspect(%Fact{failed_checks: @checks}) =~ "prices_test"

      reset(ctx)
      accept!(ctx, @checks_failed)
      assert [%Fact{state: :open}] = facts()
      assert stored() == nil
    end

    test "are gone once the record is cleared, by an event, a close or an accept", ctx do
      # Each body has another time: one sent twice is refused.
      for {path, changes, offset} <- [
            {@checks_failed, %{"state" => "cleared"}, -20},
            {"work-item-events/change-closed.json", %{}, -30},
            {"work-item-events/change-accepted.json", %{}, -40}
          ] do
        reset(ctx)
        accept!(ctx, @checks_failed, offset, %{"failed_checks" => @checks})
        assert stored() == @checks

        accept!(ctx, path, offset + 5, changes)
        assert fact("change.checks_failed").state == :cleared, path
        assert stored() == nil, path
      end
    end

    test "a later open event replaces the summary, the checks and the time, and nothing else",
         ctx do
      accept!(ctx, @checks_failed, -30, %{"failed_checks" => @checks})
      handled = [handled_at: ~U[2026-12-01 10:00:00.000000Z], handled_by: %{"pr_1" => "x"}]
      Repo.update_all(Fact, set: handled)
      [kept] = facts()

      # The same time, and an older one.
      other = %{"summary" => "3 checks failed.", "failed_checks" => [%{"name" => "lint"}]}
      accept!(ctx, @checks_failed, -30, other)
      accept!(ctx, @checks_failed, -31, other)
      assert facts() == [kept]
      assert stored() == @checks

      accept!(ctx, @checks_failed, -20, other)
      assert [now] = facts()
      assert now.summary == "3 checks failed."
      assert DateTime.diff(now.reported_at, kept.reported_at) == 10
      assert %{now | summary: kept.summary, reported_at: kept.reported_at} == kept
      assert stored() == [%{"name" => "lint"}]

      # A later event without them leaves none.
      accept!(ctx, @checks_failed, -10)
      assert stored() == nil
    end

    test "no log has their text, also when the event is refused or cannot be stored", ctx do
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)

      checks = %{"failed_checks" => @checks}

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          accept!(ctx, @checks_failed, -30, checks)
          accept!(ctx, @checks_failed, -29, checks)
          accept!(ctx, @checks_failed, -28, %{"state" => "cleared"})
          accept!(ctx, @checks_failed, -27, checks)

          refused = body(ctx, @checks_failed, 0, Map.put(checks, "summary", ""))
          assert json_response(send_post(ctx, refused), 400) == @invalid

          reset(ctx)

          Repo.query!("""
          ALTER TABLE work_item_facts
            ADD CONSTRAINT refused_in_this_test CHECK (kind <> 'change.checks_failed') NOT VALID
          """)

          conn = send_post(ctx, body(ctx, @checks_failed, 0, checks))
          assert json_response(conn, 503) == %{"error" => "unavailable"}
        end)

      # The queries are in the log, and so is the failure.
      assert log =~ ~s(FROM "work_item_facts")
      assert log =~ "an adapter's work item event could not be stored"
      refute log =~ "prices_test"
    end
  end

  describe "the checks that passed" do
    @checks_running "work-item-events/change-checks-running.json"
    @checks_passed "work-item-events/change-checks-passed.json"
    @passed [
      %{"name" => "test", "state" => "passed"},
      %{"name" => "deploy", "state" => "no_result"}
    ]
    @read [{"test", "passed"}, {"deploy", "no_result"}]

    defp passed!(ctx, version, offset, checks \\ @passed),
      do: accept!(ctx, @checks_passed, offset, %{"key" => version, "checks" => checks})

    # The checks of the change request, as a run reads them.
    defp read_checks(ctx) do
      assert [%{collection: @collection, ref: @ref, checks: checks}] =
               Apiary.Facts.Reader.change_requests(ctx.work_item, nil)

      {checks.version, checks.state, Enum.map(checks.items, &{&1.name, &1.state})}
    end

    test "are kept while the event is open, and gone once it is cleared, by an event, a close or an accept",
         ctx do
      stored = fn ->
        Repo.one(from f in Fact, where: f.kind == "change.checks_passed", select: f.checks)
      end

      for {path, offset} <- [
            {"work-item-events/change-checks-passed-cleared.json", -20},
            {"work-item-events/change-closed.json", -30},
            {"work-item-events/change-accepted.json", -40}
          ] do
        reset(ctx)
        # A member that the schema does not define is not kept.
        checks = List.update_at(@passed, 0, &Map.put(&1, "acme_member", "x"))
        accept!(ctx, @checks_passed, offset, %{"checks" => checks})
        assert stored.() == @passed
        # No read of a whole record loads them.
        assert %Fact{state: :open, checks: nil} = fact("change.checks_passed")

        accept!(ctx, path, offset + 5)
        assert fact("change.checks_passed").state == :cleared, path
        assert stored.() == nil, path
      end
    end

    test "a later open event replaces the checks and the time, and nothing else", ctx do
      passed!(ctx, "v1", -30)
      [kept] = facts()

      # The same time, and an older one.
      list = [%{"name" => "test", "state" => "passed"}]
      passed!(ctx, "v1", -30, list)
      passed!(ctx, "v1", -31, list)
      assert facts() == [kept]
      assert read_checks(ctx) == {"v1", "passed", @read}

      passed!(ctx, "v1", -20, list)
      assert [now] = facts()
      assert DateTime.diff(now.reported_at, kept.reported_at) == 10
      assert %{now | reported_at: kept.reported_at} == kept
      assert read_checks(ctx) == {"v1", "passed", [{"test", "passed"}]}

      # A check that starts late: cleared, then open again with the whole list.
      cleared = "work-item-events/change-checks-passed-cleared.json"
      accept!(ctx, cleared, -10, %{"key" => "v1"})
      assert read_checks(ctx) == {nil, "unknown", []}
      passed!(ctx, "v1", 0)
      assert read_checks(ctx) == {"v1", "passed", @read}
    end

    test "are at most 1,000, each with a name of at most 300 characters", ctx do
      checks = List.duplicate(%{"name" => String.duplicate("界", 300), "state" => "passed"}, 1000)
      passed!(ctx, "v1", 0, checks)
      assert {"v1", "passed", items} = read_checks(ctx)
      assert length(items) == 1000

      more = List.duplicate(%{"name" => "test", "state" => "passed"}, 1001)
      refused = body(ctx, @checks_passed, 1, %{"checks" => more})
      assert json_response(send_post(ctx, refused), 400) == @invalid
    end

    test "of an old version never make a new version passed", ctx do
      # The event of the old version was never cleared.
      passed!(ctx, "old", -30)
      accept!(ctx, @checks_running, -20, %{"key" => "new"})
      assert read_checks(ctx) == {"new", "running", []}
      accept!(ctx, @checks_failed, -19, %{"key" => "new"})
      assert read_checks(ctx) == {"new", "failed", []}

      # It arrives after the event of the new version, with an earlier time.
      reset(ctx)
      accept!(ctx, @checks_running, -10, %{"key" => "new"})
      passed!(ctx, "old", -11)
      assert read_checks(ctx) == {"new", "running", []}
    end
  end

  describe "another adapter, another collection" do
    test "a version sent to another adapter is no subject of that adapter's event", ctx do
      # One artifact's versions went to two targets: the third to another adapter, while
      # it points to the first adapter's change request.
      %{adapter: other, access_key: key, pair: pair} = connectable_adapter_fixture()
      describe_source(other, "example-source-events.json")
      connection_fixture(ctx.scope, other, :connected)

      third =
        version_fixture(ctx.artifact, 3,
          delivery: :delivered,
          delivery_adapter_id: other.id,
          delivery_collection_ref: "R_2002",
          change_request_id: ctx.change_request.id
        )

      written =
        body(ctx, "work-item-events/change-accepted.json", 0, %{
          "change_request_id" => third.public_id,
          "target" => %{"collection" => "R_2002"}
        })

      ctx |> send_post(written, key_id: key.key_id, seed: pair.secret) |> no_content!()

      assert facts() == []
      assert %ChangeRequest{state: :open} = row(ctx)
    end

    test "a version sent to another collection gets a change request there, and each event reaches its change request",
         ctx do
      artifact = artifact_fixture(ctx.work_item, "pull-request", "t-3")

      place = fn collection ->
        %{adapter_id: ctx.adapter.id, collection: collection, path: nil}
      end

      # A version of the artifact, sent to `collection` as a send does it.
      sent = fn version, collection ->
        row = Apiary.ChangeRequests.for_version(version, place.(collection))

        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [
            delivery: :sent,
            delivery_adapter_id: ctx.adapter.id,
            delivery_collection_ref: collection,
            change_request_id: row.id
          ]
        )

        row
      end

      first = version_fixture(artifact, 1)
      x = sent.(first, "R_X")

      # The second version follows the first one's change request at R_X, and none at
      # R_Y: its entry there has no `previous`.
      second = version_fixture(artifact, 2)
      assert Apiary.ChangeRequests.current(second, place.("R_X")).id == x.id
      assert Apiary.ChangeRequests.current(second, place.("R_Y")) == nil
      y = sent.(second, "R_Y")
      assert y.id != x.id
      assert {y.collection, x.collection} == {"R_Y", "R_X"}

      # A third version to R_X follows the change request there.
      third = version_fixture(artifact, 3)
      assert sent.(third, "R_X").id == x.id

      accept!(ctx, "work-item-events/change-accepted.json", 0, %{
        "change_request_id" => second.public_id,
        "target" => %{"collection" => "R_Y"}
      })

      assert %ChangeRequest{state: :accepted} = Repo.get!(ChangeRequest, y.id)
      assert %ChangeRequest{state: :open} = Repo.get!(ChangeRequest, x.id)

      accept!(ctx, "work-item-events/change-accepted.json", 1, %{
        "kind" => "change.closed",
        "change_request_id" => first.public_id,
        "target" => %{"collection" => "R_X"}
      })

      assert %ChangeRequest{state: :closed} = Repo.get!(ChangeRequest, x.id)

      assert facts() |> Enum.map(&{&1.kind, &1.change_request_id}) |> Enum.sort() ==
               Enum.sort([{"change.accepted", y.id}, {"change.closed", x.id}])
    end

    test "one ref under two collections is two change requests", ctx do
      other =
        change_request_fixture(ctx.work_item,
          adapter_id: ctx.adapter.id,
          collection: "R_2002",
          external_ref: @ref
        )

      accept!(ctx, "work-item-events/change-closed.json")

      assert [%Fact{change_request_id: id}] = facts()
      assert id == ctx.change_request.id
      assert %ChangeRequest{state: :closed} = row(ctx)
      assert %ChangeRequest{state: :open} = Repo.get!(ChangeRequest, other.id)
    end
  end

  describe "an event that cannot be stored" do
    @tag :capture_log
    test "is 503 unavailable, signed, and keeps nothing", ctx do
      # The table refuses the record, inside the test's transaction.
      Repo.query!("""
      ALTER TABLE work_item_facts
        ADD CONSTRAINT refused_in_this_test CHECK (kind <> 'change.conflicted') NOT VALID
      """)

      conn = send_post(ctx, body(ctx, "work-item-events/change-conflicted.json"))
      assert json_response(conn, 503) == %{"error" => "unavailable"}
      assert signed_answer?(conn)
      assert facts() == []
    end
  end

  describe "a seen change request" do
    # A change request that no run opened, at the contract's collection, with a ref that
    # no other row has.
    setup ctx do
      seen =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "77"
        )

      %{seen: seen, of_seen: %{"change_ref" => %{"collection" => @collection, "ref" => "77"}}}
    end

    defp seen_event(ctx, kind, offset, changes \\ %{}) do
      changes = Map.merge(Map.put(ctx.of_seen, "kind", kind), changes)
      accept!(ctx, "work-item-events/change-conflicted-change-ref.json", offset, changes)
    end

    test "its record has no work item and no workspace, and its workspaces are told", ctx do
      public_id = ctx.seen.public_id
      Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(ctx.work_item.workspace_id))
      :ok = ChangeRequests.subscribe(ctx.scope)
      seen_event(ctx, "change.conflicted", 0)
      assert_received {:change_requests_changed, [^public_id]}

      # A late event changes nothing, and tells no one.
      seen_event(ctx, "change.conflicted", -30)
      refute_received {:change_requests_changed, _ids}

      assert [%Fact{kind: "change.conflicted", state: :open} = kept] = facts()
      assert kept.change_request_id == ctx.seen.id
      assert {kept.work_item_id, kept.workspace_id} == {nil, nil}
      assert kept.organisation_id == ctx.scope.organisation.id
      refute_receive {:work_items_changed, _ids}, 50

      # No read of a work item's records finds it.
      assert Repo.all(from f in Fact, where: f.work_item_id == ^ctx.work_item.id) == []
    end

    test "closed ends it, and the end of the close opens it again", ctx do
      seen_event(ctx, "change.conflicted", -30)
      seen_event(ctx, "change.closed", -20)

      assert %ChangeRequest{state: :closed, ended_at: %DateTime{}} =
               Repo.get!(ChangeRequest, ctx.seen.id)

      assert fact("change.conflicted").state == :cleared

      seen_event(ctx, "change.closed", -10, %{"state" => "cleared"})
      assert %ChangeRequest{state: :open, ended_at: nil} = Repo.get!(ChangeRequest, ctx.seen.id)

      seen_event(ctx, "change.accepted", -5)
      assert %ChangeRequest{state: :accepted} = Repo.get!(ChangeRequest, ctx.seen.id)
      assert %ChangeRequest{state: :open} = row(ctx)
    end

    test "accepted ends it and clears its other open records", ctx do
      seen_event(ctx, "change.conflicted", -30)
      seen_event(ctx, "change.checks_running", -29)
      seen_event(ctx, "change.accepted", -20)

      assert %ChangeRequest{state: :accepted, ended_at: %DateTime{}} =
               Repo.get!(ChangeRequest, ctx.seen.id)

      assert for(f <- facts(), do: {f.kind, f.state}) == [
               {"change.accepted", :open},
               {"change.checks_running", :cleared},
               {"change.conflicted", :cleared}
             ]
    end

    test "it is no subject once its organisation's connection to the adapter ended", ctx do
      # The connection alone ends, so the collection is still linked.
      Repo.update_all(from(c in Connection, where: c.id == ^ctx.connection.id),
        set: [state: :ended, ended_at: DateTime.utc_now(), ended_reason: :adapter_reported]
      )

      assert Apiary.ChangeRequests.workspaces_of(ctx.seen) == [ctx.scope.workspace.id]

      seen_event(ctx, "change.closed", -3)
      assert facts() == []
      assert %ChangeRequest{state: :open, ended_at: nil} = Repo.get!(ChangeRequest, ctx.seen.id)
    end

    test "handed over is what its open records say", ctx do
      seen_event(ctx, "change.handed_over", -10)
      assert Repo.get!(ChangeRequest, ctx.seen.id).handed_over_reported

      seen_event(ctx, "change.handed_over", -5, %{"state" => "cleared"})
      refute Repo.get!(ChangeRequest, ctx.seen.id).handed_over_reported
    end

    test "it is no subject while no workspace has its collection", ctx do
      linked = from c in Collection, where: c.id == ^ctx.collection.id

      # Assigned to a workspace with its Backlog off: not linked.
      Repo.update_all(linked, set: [backlog: false])
      seen_event(ctx, "change.conflicted", -3)
      assert facts() == []

      # A target of the workspace at the collection is enough.
      target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        adapter_id: ctx.adapter.id,
        collection_external_ref: @collection
      })

      seen_event(ctx, "change.conflicted", -2)
      assert [%Fact{change_request_id: id}] = facts()
      assert id == ctx.seen.id
    end

    test "another adapter's seen change request is no subject", ctx do
      other = connectable_adapter_fixture().adapter

      Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.seen.id),
        set: [adapter_id: other.id]
      )

      seen_event(ctx, "change.conflicted", -3)
      assert facts() == []
    end
  end

  describe "the page is told" do
    test "a changed work item's workspace hears its id, and a repeat says nothing", ctx do
      Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(ctx.work_item.workspace_id))
      id = ctx.work_item.public_id

      accept!(ctx, "work-item-events/change-conflicted.json", -10)
      assert_receive {:work_items_changed, [^id]}

      accept!(ctx, "work-item-events/change-conflicted.json", -5)
      refute_receive {:work_items_changed, _ids}, 50

      accept!(ctx, "work-item-events/case-replied.json")
      assert_receive {:work_items_changed, [^id]}
    end

    test "an event of a change request tells each work item linked to it, once", ctx do
      other = work_item_fixture(ctx.scope, external_ref: "acme/shop#13")
      removed = work_item_fixture(ctx.scope, external_ref: "acme/shop#14")

      for {work_item, removed_at} <- [
            {ctx.work_item, nil},
            {other, nil},
            {removed, DateTime.utc_now()}
          ] do
        Repo.insert!(%Link{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          change_request_id: ctx.change_request.id,
          evidence: :member,
          removed_at: removed_at
        })
      end

      Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(ctx.work_item.workspace_id))
      accept!(ctx, "work-item-events/change-conflicted.json", -10)
      assert_receive {:work_items_changed, ids}
      assert Enum.sort(ids) == Enum.sort([ctx.work_item.public_id, other.public_id])
      refute_receive {:work_items_changed, _ids}, 50
    end

    test "an event of a seen change request tells its linked work items", ctx do
      seen =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "77"
        )

      {:ok, _link} = Links.link_by_member(ctx.scope, ctx.work_item, seen)
      Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(ctx.work_item.workspace_id))
      :ok = ChangeRequests.subscribe(ctx.scope)
      {id, seen_id} = {ctx.work_item.public_id, seen.public_id}
      changes = %{"change_ref" => %{"collection" => @collection, "ref" => "77"}}

      accept!(ctx, "work-item-events/change-conflicted-change-ref.json", -10, changes)
      assert_receive {:work_items_changed, [^id]}
      assert_receive {:change_requests_changed, [^seen_id]}

      accept!(ctx, "work-item-events/change-conflicted-change-ref.json", -5, changes)
      refute_receive {:work_items_changed, _ids}, 50
    end
  end
end

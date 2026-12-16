defmodule ApiaryWeb.Contract.ChangesSeenControllerTest do
  # `POST /v1/changes-seen`, an adapter's report of change requests, through
  # `ApiaryWeb.Contract.AdapterRequest`: every body of the contract's `changes-seen/` and
  # `closed/changes-seen-*` fixtures, each a signed 204 that keeps its changes; every body
  # of `invalid/changes-seen-*`, each a 400; the answers in the contract's order; the
  # collections that are taken; what the newest `time` replaces; listings; and what
  # follows a report: the links, the messages and the events of its change requests.
  #
  # The contract's clock is pinned to one second for each test (`pin_clock/0`), as in
  # `ApiaryWeb.Contract.WorkItemEventsControllerTest`. Not async: the clock and the
  # edition's stub are the application's environment.
  use ApiaryWeb.ConnCase, async: false
  use Oban.Testing, repo: Apiary.Repo

  import Ecto.Query
  import Apiary.ContractFixtures, only: [signed_post: 5, signed_answer?: 1, unsigned_answer?: 1]
  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SourcesFixtures, only: [key_scope: 1]
  import Apiary.WorkItemsFixtures

  alias Apiary.{ChangeRequests, Edition, EditionStubs, Repo, WorkItems}
  alias Apiary.Adapters.{Collection, Connections, SeenRequestsPurge}
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Listing}
  alias Apiary.Nodes.Node
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag needs: :factory

  @fixtures Path.expand("../../fixtures/integration-contract/adapter", __DIR__)
  @target "/v1/changes-seen"
  @invalid %{"error" => "invalid_request"}
  @forbidden %{"error" => "forbidden"}
  @collection "R_1001"
  @event "changes-seen/code-host-event.json"
  @with_write_path "changes-seen/code-host-event-write-path.json"
  @with_body "changes-seen/code-host-event-author-and-body.json"
  @members ~w(url change_kind title links urls texts write_path) ++
             ~w(base_ref author_name created_at body body_format)

  # The edition narrows the rights of an adapter's key: its role posts no change requests.
  defmodule NoPost do
    @moduledoc false
    def check(_scope, :"changes_seen.post", _subject), do: {:error, :forbidden}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  # An adapter, connected, with the three collections of the contract's bodies linked to
  # the workspace.
  setup do
    pin_clock()
    %{scope: scope} = sign_up_fixture()
    %{adapter: adapter, access_key: key, pair: pair} = connectable_adapter_fixture()
    {connection, _nonce} = connection_fixture(scope, adapter, :connected)

    collection =
      source_collection_fixture(scope, connection, %{
        external_ref: @collection,
        target_system: "code.example.com",
        target_path: "acme/shop"
      })

    for ref <- ~w(HELP ADS),
        do: source_collection_fixture(scope, connection, %{external_ref: ref})

    %{
      scope: scope,
      adapter: adapter,
      key: key,
      seed: pair.secret,
      connection: connection,
      collection: collection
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

  defp at(offset), do: DateTime.from_unix!(SignedRequest.now() + offset)
  defp now_time(offset), do: offset |> at() |> DateTime.to_iso8601()

  # The contract's body `path` as the adapter sends it `offset` seconds from now, with
  # `changes` merged in.
  defp body(path, offset \\ 0, changes \\ %{}),
    do: path |> fixture() |> Map.put("time", now_time(offset)) |> Map.merge(changes)

  # The body `path` with `set` merged into its one change.
  defp with_change(path, offset, set) do
    written = body(path, offset)
    [change] = written["changes"]
    %{written | "changes" => [Map.merge(change, set)]}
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

  defp accept!(ctx, body) do
    conn = send_post(ctx, body)
    assert conn.status == 204
    assert conn.resp_body == ""
    assert signed_answer?(conn)
  end

  defp refuse!(ctx, body, status, answer) do
    conn = send_post(ctx, body)
    assert json_response(conn, status) == answer
    assert signed_answer?(conn)
  end

  # The rows, each with its body, which a query reads only where it asks for it.
  defp rows do
    Repo.all(from c in ChangeRequest, order_by: c.external_ref, select_merge: %{body: c.body})
  end

  # What a change of a body is in its row.
  defp reported(row),
    do: Map.new(@members, &{&1, Map.fetch!(row, String.to_existing_atom(&1))})

  defp written(change) do
    @members |> Map.new(&{&1, change[&1]}) |> Map.update!("created_at", &time/1)
  end

  defp time(nil), do: nil

  defp time(written) do
    {:ok, time, 0} = DateTime.from_iso8601(written)
    time
  end

  describe "the contract's bodies" do
    test "each of changes-seen/ and closed/ is a signed 204 that keeps its changes", ctx do
      paths = fixtures("changes-seen/*.json") ++ fixtures("closed/changes-seen-*.json")
      assert length(paths) == 17

      for {path, index} <- Enum.with_index(paths) do
        # The two parts of one listing are sent in the order of their names.
        unless path == "changes-seen/code-host-listing-1-part-2.json",
          do: Repo.delete_all(Listing)

        Repo.delete_all(ChangeRequest)
        sent = body(path, index - 100)
        accept!(ctx, sent)

        kept = rows()
        assert Enum.map(kept, & &1.external_ref) == Enum.map(sent["changes"], & &1["ref"]), path

        for {row, change} <- Enum.zip(kept, sent["changes"]) do
          assert reported(row) == written(change), path
          assert {row.origin, row.state, row.work_item_id} == {:seen, :open, nil}
          assert row.organisation_id == ctx.scope.organisation.id
          assert {row.adapter_id, row.collection} == {ctx.adapter.id, sent["collection_ref"]}
          assert DateTime.to_iso8601(row.seen_at) == sent["time"]
          assert row.public_id =~ ~r/\Acr_/
        end
      end

      Repo.delete_all(ChangeRequest)
      accept!(ctx, body(@event, 0))
      assert [%ChangeRequest{path: "acme/shop"}] = rows()
    end

    test "each of invalid/ is 400 invalid_request, signed, as written, and keeps nothing", ctx do
      paths = fixtures("invalid/changes-seen-*.json")
      assert length(paths) == 41

      # The contract's time is far from the clock: the body's 400 comes before the time's 401.
      for path <- paths do
        conn = send_post(ctx, raw(path))
        assert json_response(conn, 400) == @invalid, path
        assert signed_answer?(conn), path
      end

      assert rows() == []
    end

    test "a member twice, a pointer that the schema does not define and a url past 2,048 are 400",
         ctx do
      twice = String.replace(raw(@event), ~s("version": 1), ~s("version": 1, "version": 1))
      assert twice != raw(@event)
      refuse!(ctx, twice, 400, @invalid)

      refuse!(ctx, body(@event, 0, %{"must_understand" => ["/changes/0/extra"]}), 400, @invalid)

      for member <- ~w(links urls) do
        long = "https://code.example.com/" <> String.duplicate("a", 2024)
        refuse!(ctx, with_change(@event, 0, %{member => [long]}), 400, @invalid)
      end

      refuse!(ctx, with_change(@event, 0, %{"title" => "a\u0000b"}), 400, @invalid)
      assert rows() == []

      accept!(ctx, body(@with_write_path, 0, %{"must_understand" => ["/changes/0/write_path"]}))
      assert [%ChangeRequest{write_path: "shop-12-delivery-date"}] = rows()
    end

    test "the members about the base, the author and the text are read", ctx do
      pointers =
        for member <- ~w(base_ref author_name created_at body body_format),
            do: "/changes/0/#{member}"

      accept!(ctx, body(@with_body, 0, %{"must_understand" => pointers}))
      assert [%ChangeRequest{base_ref: "main", author_name: "Dana Example"}] = rows()
    end

    test "an empty body is none, and takes its format with it", ctx do
      accept!(ctx, body(@with_body, -10))
      assert [%ChangeRequest{body: "Closes" <> _, body_format: "markdown"}] = rows()

      accept!(ctx, with_change(@with_body, 0, %{"body" => ""}))
      assert [%ChangeRequest{body: nil, body_format: nil, base_ref: "main"}] = rows()
    end

    test "a created_at on a day that no month has is 400", ctx do
      body = with_change(@with_body, 0, %{"created_at" => "2026-02-30T08:30:00Z"})
      refuse!(ctx, body, 400, @invalid)
      assert rows() == []
    end

    test "a ref twice in one body is kept once, as named last", ctx do
      [change] = fixture(@event)["changes"]
      last = %{change | "title" => "Named last"}
      accept!(ctx, body(@event, 0, %{"changes" => [change, last]}))
      assert [%ChangeRequest{title: "Named last"}] = rows()
    end

    test "a title and a text with markup are kept as given", ctx do
      markup = "<script>alert('x')</script> & [a](https://a.example.com)"
      accept!(ctx, with_change(@event, 0, %{"title" => markup, "texts" => [markup]}))
      assert [%ChangeRequest{title: ^markup, texts: [^markup]}] = rows()
    end
  end

  describe "the order of the answers" do
    test "413 for a body over 1 MiB", ctx do
      conn = send_post(ctx, String.duplicate(" ", 1024 * 1024 + 1))
      assert json_response(conn, 413) == %{"error" => "payload_too_large"}
    end

    test "the body's 400, then the time's 401 and a replay's, unsigned", ctx do
      Edition.put_test_stub(NoPost)
      late = body(@event, -301)
      refuse!(ctx, Map.delete(late, "changes"), 400, @invalid)

      conn = send_post(ctx, late)
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert unsigned_answer?(conn)

      refuse!(ctx, body(@event), 403, @forbidden)
      conn = send_post(ctx, body(@event))
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
      assert unsigned_answer?(conn)
    end

    test "403 forbidden before any collection", ctx do
      Edition.put_test_stub(NoPost)
      refuse!(ctx, body(@event), 403, @forbidden)
      refuse!(ctx, body(@event, 0, %{"collection_ref" => "NEVER"}), 403, @forbidden)
      assert rows() == []
    end

    test "connection_ended, connection_suspended and collection_not_linked, then a part's 400",
         ctx do
      refusal = fn name -> fixture("refusal/#{name}.json") end
      part = &body("changes-seen/code-host-listing-1-part-#{&1}.json", &2, &3)

      accept!(ctx, part.(1, 0, %{}))
      disagrees = put_in(part.(2, 1, %{}), ["listing", "started_at"], "2026-12-08T08:58:00Z")
      refuse!(ctx, disagrees, 400, @invalid)

      # The same part, of a collection that is not linked: the collection's answer is first.
      Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id),
        set: [workspace_id: nil]
      )

      refuse!(
        ctx,
        Map.put(disagrees, "time", now_time(2)),
        409,
        refusal.("collection-not-linked")
      )

      refuse!(
        ctx,
        Map.merge(disagrees, %{"time" => now_time(2), "collection_ref" => "NEVER"}),
        409,
        refusal.("collection-not-linked")
      )

      Edition.put_test_stub(EditionStubs.OutOfUse)
      Process.put(:out_of_use, [ctx.scope.organisation.id])
      refuse!(ctx, Map.put(disagrees, "time", now_time(3)), 409, refusal.("connection-suspended"))

      {:ok, _} = Connections.end_connection(key_scope(ctx.key), ctx.connection.public_id)
      refuse!(ctx, Map.put(disagrees, "time", now_time(4)), 409, refusal.("connection-ended"))

      # The refused parts changed nothing.
      assert ["#34", "#35"] = Enum.map(rows(), & &1.external_ref)
      assert [%Listing{parts: [1]}] = Repo.all(Listing)
    end

    @tag :capture_log
    test "503 unavailable, signed, when the report cannot be stored, which keeps nothing", ctx do
      # The table refuses the last of the three rows, inside the test's transaction.
      Repo.query!("""
      ALTER TABLE change_requests
        ADD CONSTRAINT refused_in_this_test CHECK (external_ref <> '#36') NOT VALID
      """)

      conn = send_post(ctx, body("changes-seen/code-host-event-three-changes.json"))
      assert json_response(conn, 503) == %{"error" => "unavailable"}
      assert signed_answer?(conn)
      assert rows() == []
    end
  end

  describe "the collections that are taken" do
    defp set_collection(ctx, set),
      do: Repo.update_all(from(c in Collection, where: c.id == ^ctx.collection.id), set: set)

    defp target!(ctx) do
      target_fixture(%{
        organisation_id: ctx.scope.organisation.id,
        workspace_id: ctx.scope.workspace.id,
        adapter_id: ctx.adapter.id,
        collection_external_ref: @collection
      })
    end

    test "one that a workspace has as a target alone, until no workspace has it", ctx do
      set_collection(ctx, workspace_id: nil)
      refuse!(ctx, body(@event, 0), 409, %{"error" => "collection_not_linked"})

      target = target!(ctx)
      accept!(ctx, body(@event, 1))
      assert [%ChangeRequest{external_ref: "#34"}] = rows()

      Repo.delete!(target)
      refuse!(ctx, body(@event, 2), 409, %{"error" => "collection_not_linked"})
    end

    test "one of a source with no items", ctx do
      set_collection(ctx, workspace_id: nil, items: false)
      Repo.update_all(from(n in Node, where: n.id == ^ctx.adapter.id), set: [items: false])
      target!(ctx)
      accept!(ctx, body(@event))
      assert [%ChangeRequest{}] = rows()
    end
  end

  describe "the newest time" do
    test "replaces what is held, the same time too, and an older one changes nothing", ctx do
      accept!(ctx, body(@with_write_path, -20))
      assert [%ChangeRequest{write_path: "shop-12-delivery-date"} = first] = rows()

      older = %{"title" => "Older", "write_path" => "older"}
      accept!(ctx, with_change(@event, -30, older))
      assert rows() == [first]

      # The same time, with no write path: the one that was held goes.
      accept!(ctx, with_change(@event, -20, %{"title" => "The same time"}))
      assert [%ChangeRequest{title: "The same time", write_path: nil} = same] = rows()

      assert {same.id, same.public_id, same.opened_at} ==
               {first.id, first.public_id, first.opened_at}

      newer = %{"title" => "Newer", "url" => "https://code.example.com/p/1", "links" => []}
      accept!(ctx, with_change(@with_write_path, -10, newer))

      assert [
               %ChangeRequest{title: "Newer", links: [], write_path: "shop-12-delivery-date"} =
                 row
             ] =
               rows()

      assert {row.url, row.seen_at} == {"https://code.example.com/p/1", at(-10)}
    end

    test "replaces the base, the author, the time and the text, and one with none removes each",
         ctx do
      accept!(ctx, body(@with_body, -20))
      [change] = fixture(@with_body)["changes"]
      assert [row] = rows()
      assert reported(row) == written(change)

      newer = %{
        "base_ref" => "next",
        "author_name" => "Robin Example",
        "created_at" => "2026-12-07T08:30:00Z",
        "body" => "Another text.",
        "body_format" => "text"
      }

      accept!(ctx, with_change(@with_body, -10, newer))
      assert [row] = rows()
      assert reported(row) == change |> Map.merge(newer) |> written()
      assert row.opened_at != row.created_at

      accept!(ctx, body(@with_write_path, 0))
      assert [row] = rows()
      assert Map.take(reported(row), Map.keys(newer)) == Map.from_keys(Map.keys(newer), nil)
    end

    test "of one change leaves the others of the body as they are", ctx do
      path = "changes-seen/code-host-event-three-changes.json"
      accept!(ctx, with_change(@event, -10, %{"title" => "Newer"}))
      accept!(ctx, body(path, -20))

      assert [{"#34", "Newer"}, {"#35", _}, {"#36", _}] =
               Enum.map(rows(), &{&1.external_ref, &1.title})
    end
  end

  describe "a change request that Qory Apiary holds" do
    test "a run's takes the write path, and a report older than the one it has changes nothing",
         ctx do
      change_request_fixture(work_item_fixture(ctx.scope),
        adapter_id: ctx.adapter.id,
        collection: @collection,
        external_ref: "#34"
      )

      accept!(ctx, body(@with_write_path, -10))
      assert [%ChangeRequest{write_path: "shop-12-delivery-date", origin: :run} = row] = rows()
      assert row.seen_at == at(-10)

      accept!(ctx, with_change(@event, -20, %{"title" => "Older"}))
      assert rows() == [row]

      accept!(ctx, body(@event, -5))
      assert [%ChangeRequest{write_path: nil}] = rows()
    end

    test "a run's is the same row, with its state and the reply's url, reported or not before",
         ctx do
      run =
        change_request_fixture(work_item_fixture(ctx.scope),
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "#34",
          url: "https://code.example.com/reply/34",
          state: :accepted,
          ended_at: ~U[2026-11-21 09:00:00.000000Z]
        )

      accept!(ctx, body(@event, -10))
      accept!(ctx, body(@event, -5))
      assert [row] = rows()
      [change] = fixture(@event)["changes"]
      assert reported(row) == %{written(change) | "url" => "https://code.example.com/reply/34"}

      kept = [:id, :origin, :work_item_id, :workspace_id, :state, :ended_at, :path]
      assert Map.take(row, kept) == Map.take(run, kept)
    end

    test "a seen one that is closed stays closed", ctx do
      seen =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "#34",
          state: :closed,
          ended_at: ~U[2026-11-21 09:00:00.000000Z]
        )

      accept!(ctx, body(@event))

      assert [%ChangeRequest{state: :closed, title: "Delivery date on the order page"} = row] =
               rows()

      assert {row.id, row.ended_at} == {seen.id, seen.ended_at}
    end

    test "one of another organisation, with a warning, or of another adapter is left as it is",
         ctx do
      of_other =
        seen_change_request_fixture(scope_fixture().organisation.id,
          adapter_id: ctx.adapter.id,
          collection: @collection,
          external_ref: "#34"
        )

      elsewhere =
        seen_change_request_fixture(ctx.scope.organisation.id,
          adapter_id: connectable_adapter_fixture().adapter.id,
          collection: @collection,
          external_ref: "#35"
        )

      sent = body("changes-seen/code-host-event-three-changes.json")
      log = ExUnit.CaptureLog.capture_log(fn -> accept!(ctx, sent) end)
      assert log =~ "change_request=#{of_other.public_id}"
      refute log =~ elsewhere.public_id
      refute log =~ "https://code.example.com"

      for row <- [of_other, elsewhere], do: assert(Repo.get!(ChangeRequest, row.id) == row)

      made = Enum.reject(rows(), &(&1.id in [of_other.id, elsewhere.id]))
      assert Enum.map(made, & &1.external_ref) == ["#35", "#36"]
      assert Enum.all?(made, &(&1.organisation_id == ctx.scope.organisation.id))
    end
  end

  describe "a listing" do
    defp part(number, offset, listing \\ %{}) do
      "changes-seen/code-host-listing-1-part-#{number}.json"
      |> body(offset)
      |> Map.update!("listing", &Map.merge(&1, listing))
    end

    test "in parts is complete with its last, and closes and removes nothing", ctx do
      accept!(ctx, with_change(@event, -30, %{"ref" => "#1"}))
      [left_out] = rows()

      accept!(ctx, part(2, -20))
      assert [%Listing{parts: [2], last_part: 2, completed_at: nil}] = Repo.all(Listing)
      accept!(ctx, part(1, -19))
      assert [%Listing{} = listing] = Repo.all(Listing)
      assert {listing.external_id, listing.parts} == {"changes-1", [1, 2]}
      assert listing.collection_id == ctx.collection.id
      assert listing.started_at == ~U[2026-12-08 08:59:00Z]
      assert %DateTime{} = listing.completed_at

      assert [^left_out | listed] = rows()
      assert Enum.map(listed, & &1.external_ref) == ["#34", "#35", "#36"]

      # A complete listing with no change leaves every one as it is.
      before = rows()
      accept!(ctx, body("changes-seen/code-host-listing-empty.json", -10))
      assert rows() == before
    end

    test "a part that disagrees with the parts before it is 400, and changes nothing", ctx do
      accept!(ctx, part(2, -20))
      [kept] = Repo.all(Listing)

      for {sent, label} <- [
            {part(1, -19, %{"started_at" => "2026-12-08T08:59:01Z"}), "another started_at"},
            {part(1, -19, %{"part" => 3}), "a part after the last"},
            {part(1, -19, %{"part" => 3, "complete" => true}), "a second last part"},
            {part(1, -19, %{"part" => 2}), "the last part, as not the last"}
          ] do
        conn = send_post(ctx, sent)
        assert json_response(conn, 400) == @invalid, label
        assert signed_answer?(conn)
      end

      assert Repo.all(Listing) == [kept]
      assert Enum.map(rows(), & &1.external_ref) == ["#36"]
    end

    test "a part sent again is taken again, before the listing is complete and after", ctx do
      accept!(ctx, part(1, -20))
      accept!(ctx, part(1, -19))
      assert [%Listing{parts: [1], last_part: nil}] = Repo.all(Listing)

      accept!(ctx, part(2, -18))
      assert [%Listing{parts: [1, 2], completed_at: %DateTime{}} = complete] = Repo.all(Listing)
      accept!(ctx, part(2, -17))
      accept!(ctx, part(1, -16))
      assert Repo.all(Listing) == [complete]
      assert Enum.map(rows(), & &1.seen_at) == [at(-16), at(-16), at(-17)]
    end

    test "the same id of another collection is another listing", ctx do
      accept!(ctx, part(1, -20))
      accept!(ctx, Map.put(part(1, -19, %{"complete" => true}), "collection_ref", "HELP"))
      assert Repo.aggregate(Listing, :count) == 2
    end

    test "its bookkeeping goes a day after its first part, by the job", ctx do
      accept!(ctx, part(1, -20))
      accept!(ctx, body("changes-seen/code-host-listing-empty.json", -10))
      day_ago = DateTime.add(DateTime.utc_now(), -24 * 60 * 60 - 1, :second)

      Repo.update_all(from(l in Listing, where: l.external_id == "changes-1"),
        set: [inserted_at: day_ago]
      )

      assert :ok = perform_job(SeenRequestsPurge, %{})
      assert [%Listing{external_id: "changes-2"}] = Repo.all(Listing)
      assert length(rows()) == 2
    end
  end

  describe "what follows a report" do
    # Three work items of a tracker, whose tickets' key or address the change requests of
    # the report have: one for each kind of evidence.
    test "its change requests are linked to the work items they name, and it is told", ctx do
      tracker = ticket_connection_fixture(ctx.scope)

      Repo.update_all(from(n in Node, where: n.id == ^tracker.adapter_id),
        set: [keys_unique: true]
      )

      [recorded, address, key] =
        for n <- 1..3 do
          ticket =
            backlog_ticket_fixture(ctx.scope,
              connection: tracker,
              key: "SHOP-#{n}",
              url: "https://tickets.example.com/t/#{n}"
            )

          {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
          work_item
        end

      sent = body("changes-seen/code-host-event-three-changes.json", -10)

      evidence = [
        %{"links" => ["https://tickets.example.com/t/1"], "urls" => [], "texts" => []},
        %{"links" => [], "urls" => ["https://tickets.example.com/t/2"], "texts" => []},
        %{"links" => [], "urls" => [], "texts" => ["shop-3-delivery-date"]}
      ]

      changes = Enum.zip_with(sent["changes"], evidence, &Map.merge/2)
      :ok = ChangeRequests.subscribe(ctx.scope)
      accept!(ctx, %{sent | "changes" => changes})

      for {row, {work_item, evidence}} <-
            Enum.zip(rows(), [{recorded, :recorded}, {address, :address}, {key, :key}]) do
        assert [%Link{} = link] = Repo.all(from l in Link, where: l.change_request_id == ^row.id)
        assert {link.work_item_id, link.evidence} == {work_item.id, evidence}
        id = row.public_id
        assert_receive {:change_requests_changed, [^id]}
      end

      # A newer report with no evidence unlinks the first.
      accept!(ctx, with_change(@event, -5, %{"links" => [], "urls" => [], "texts" => []}))
      refute Repo.get_by(Link, work_item_id: recorded.id)
      assert Repo.aggregate(Link, :count) == 2
    end

    test "a report that links no work item tells the workspace, and one that changes nothing does not",
         ctx do
      :ok = ChangeRequests.subscribe(ctx.scope)
      accept!(ctx, body(@event, -10))
      [%ChangeRequest{public_id: id}] = rows()
      assert_receive {:change_requests_changed, [^id]}

      # An older report, and a newer one that says the same.
      accept!(ctx, body(@event, -20))
      accept!(ctx, body(@event, -5))
      refute_receive {:change_requests_changed, _ids}, 50
      assert [%ChangeRequest{seen_at: seen_at}] = rows()
      assert seen_at == at(-5)

      accept!(ctx, body(@with_write_path, -4))
      assert_receive {:change_requests_changed, [^id]}

      # The members about the base, the author and the text, again as they were, and then
      # with another text.
      accept!(ctx, body(@with_body, -3))
      assert_receive {:change_requests_changed, [^id]}
      accept!(ctx, body(@with_body, -2))
      refute_receive {:change_requests_changed, _ids}, 50
      accept!(ctx, with_change(@with_body, -1, %{"body" => "Another text."}))
      assert_receive {:change_requests_changed, [^id]}
    end

    test "tells the work items of the change requests that it changed, in one message", ctx do
      path = "changes-seen/code-host-event-three-changes.json"
      accept!(ctx, body(path, -10))
      [source, linked, unlinked] = rows()

      tracker = ticket_connection_fixture(ctx.scope)

      [one, two] =
        for ref <- ~w(t-1 t-2),
            do: work_item_fixture(ctx.scope, connection_id: tracker.id, external_ref: ref)

      for {row, work_item, removed_at} <- [
            {linked, one, nil},
            {unlinked, two, DateTime.utc_now()}
          ] do
        Repo.insert!(%Link{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          change_request_id: row.id,
          evidence: :member,
          removed_at: removed_at
        })
      end

      taken_in = source_work_item_fixture(ctx.scope, source)
      told = Enum.sort([taken_in.public_id, one.public_id])

      :ok = WorkItems.subscribe(ctx.scope)
      sent = body(path, -9)
      changes = Enum.map(sent["changes"], &Map.put(&1, "title", "Another title"))
      accept!(ctx, %{sent | "changes" => changes})

      assert_receive {:work_items_changed, ids}
      assert Enum.sort(ids) == told
      refute_receive {:work_items_changed, _ids}, 50

      # One that changes nothing tells no one.
      accept!(ctx, %{sent | "changes" => changes, "time" => now_time(-8)})
      refute_receive {:work_items_changed, _ids}, 50
    end

    test "a match that fails is logged, and the others of the report go on: still the 204", ctx do
      work_items =
        for n <- [34, 36] do
          ticket = backlog_ticket_fixture(ctx.scope, url: "https://tickets.example.com/t/#{n}")
          {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)
          work_item
        end

      # The table refuses the link of the first, inside the test's transaction.
      Repo.query!("""
      ALTER TABLE change_request_links
        ADD CONSTRAINT refused_in_this_test CHECK (evidence <> 'recorded') NOT VALID
      """)

      sent = body("changes-seen/code-host-event-three-changes.json", -10)

      evidence = [
        %{"links" => ["https://tickets.example.com/t/34"], "urls" => []},
        %{"links" => [], "urls" => []},
        %{"links" => [], "urls" => ["https://tickets.example.com/t/36"]}
      ]

      changes = Enum.zip_with(sent["changes"], evidence, &Map.merge/2)
      :ok = ChangeRequests.subscribe(ctx.scope)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          accept!(ctx, %{sent | "changes" => changes})
        end)

      [first, second, last] = rows()
      assert log =~ "Error change_request=#{first.public_id}"
      refute log =~ "https://tickets.example.com"

      assert [%Link{evidence: :address} = link] = Repo.all(Link)
      assert {link.change_request_id, link.work_item_id} == {last.id, List.last(work_items).id}

      for %{public_id: id} <- [first, second, last],
          do: assert_receive({:change_requests_changed, [^id]})

      # The next report makes the link that failed.
      Repo.query!("ALTER TABLE change_request_links DROP CONSTRAINT refused_in_this_test")
      accept!(ctx, Map.put(%{sent | "changes" => changes}, "time", now_time(-5)))
      assert %Link{evidence: :recorded} = Repo.get_by(Link, work_item_id: hd(work_items).id)
    end

    test "an adapter's event with the change_ref of a reported change request ends it", ctx do
      describe_source(ctx.adapter, "example-source-events.json")
      accept!(ctx, body(@event, -10))

      event =
        fixture("work-item-events/change-closed.json")
        |> Map.drop(~w(change_request_id target))
        |> Map.merge(%{
          "time" => now_time(0),
          "change_ref" => %{"collection" => @collection, "ref" => "#34"}
        })

      conn =
        signed_post(build_conn(), ctx.key.key_id, ctx.seed, event,
          target: "/v1/work-item-events",
          content_type: "application/json",
          delivery: nil
        )

      assert conn.status == 204
      assert [%ChangeRequest{state: :closed}] = rows()
    end
  end
end

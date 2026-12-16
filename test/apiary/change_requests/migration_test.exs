defmodule Apiary.ChangeRequests.MigrationTest do
  # The three migrations that keep a row for each change request, point each sent version
  # to its row and validate that key, run down and up again inside the test's transaction,
  # which rolls it all back: up gives each artifact one row for each adapter and collection
  # its versions were sent to, with the newest address there, and points every sent
  # version to the row of its place; a version never sent gets none.
  #
  # The five migrations after them, which let a change request be one that an adapter saw,
  # keep a work item's links to change requests and let a fact have a url and no work
  # item, go down and up the same way: down deletes the seen rows, their records and the
  # links, and up adds each check and key not validated, which the next migration
  # validates. So does the migration that keeps a change request's write path.
  # Not async: the migrations lock `artifact_versions`, which other tests read.
  use Apiary.DataCase, async: false

  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Adapters.Feed
  alias Apiary.Artifacts.Version
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Facts.Fact

  # Running a migration up again while later ones are applied makes Ecto warn.
  @moduletag :capture_log
  @moduletag needs: :workflow_model

  @table {20_261_209_090_000, Apiary.Repo.Migrations.KeepARowForEachChangeRequest,
          "keep_a_row_for_each_change_request"}
  @link {20_261_209_090_100, Apiary.Repo.Migrations.PointEachSentVersionToItsChangeRequest,
         "point_each_sent_version_to_its_change_request"}
  @validate {20_261_209_090_200,
             Apiary.Repo.Migrations.ValidateTheChangeRequestKeyOfAnArtifactVersion,
             "validate_the_change_request_key_of_an_artifact_version"}
  # The records of adapters' events have a key to `change_requests`, so their table goes
  # down before it.
  @facts {20_261_209_090_400, Apiary.Repo.Migrations.KeepTheFactsOfAWorkItem,
          "keep_the_facts_of_a_work_item"}
  @seen {20_261_213_090_100, Apiary.Repo.Migrations.LetAChangeRequestBeOneThatAnAdapterSaw,
         "let_a_change_request_be_one_that_an_adapter_saw"}
  @seen_validate {20_261_213_090_200,
                  Apiary.Repo.Migrations.ValidateTheChecksOfASeenChangeRequest,
                  "validate_the_checks_of_a_seen_change_request"}
  @links {20_261_213_090_300, Apiary.Repo.Migrations.KeepTheLinksOfAWorkItemToChangeRequests,
          "keep_the_links_of_a_work_item_to_change_requests"}
  @fact_shape {20_261_213_090_400, Apiary.Repo.Migrations.LetAFactHaveAUrlAndNoWorkItem,
               "let_a_fact_have_a_url_and_no_work_item"}
  @fact_validate {20_261_213_090_500,
                  Apiary.Repo.Migrations.ValidateTheChecksOfAFactWithNoWorkItem,
                  "validate_the_checks_of_a_fact_with_no_work_item"}
  @write_path {20_261_213_090_700, Apiary.Repo.Migrations.KeepTheWritePathOfAChangeRequest,
               "keep_the_write_path_of_a_change_request"}
  @base_and_text {20_261_213_090_800,
                  Apiary.Repo.Migrations.KeepTheBaseAuthorTimeAndTextOfAChangeRequest,
                  "keep_the_base_author_time_and_text_of_a_change_request"}
  # A work item's key to the change request it was taken in from.
  @source {20_261_215_090_000, Apiary.Repo.Migrations.TakeInAWorkItemFromAChangeRequest,
           "take_in_a_work_item_from_a_change_request"}
  @source_validate {20_261_215_090_100,
                    Apiary.Repo.Migrations.ValidateTheSourceChangeRequestOfAWorkItem,
                    "validate_the_source_change_request_of_a_work_item"}
  # A run of the queue's key to the change request it may write to.
  @named {20_261_216_090_000, Apiary.Repo.Migrations.NameTheChangeRequestARunMayWriteTo,
          "name_the_change_request_a_run_may_write_to"}
  @named_validate {20_261_216_090_100, Apiary.Repo.Migrations.ValidateTheChangeRequestARunNames,
                   "validate_the_change_request_a_run_names"}
  # The eleven that change the tables of the four above, or have a key to one, in the order
  # they go up.
  @later [@seen, @seen_validate, @links, @fact_shape, @fact_validate, @write_path] ++
           [@base_and_text, @source, @source_validate, @named, @named_validate]
  @options [log: false, migration_lock: false]

  setup_all do
    for {version, migration, name} <- [@table, @link, @validate, @facts | @later],
        not Code.ensure_loaded?(migration) do
      Application.app_dir(:apiary, "priv/repo/migrations")
      |> Path.join("#{version}_#{name}.exs")
      |> Code.require_file()
    end

    :ok
  end

  defp down!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.down(Repo, version, migration, @options))

  defp up!({version, migration, _name}),
    do: assert(:ok = Ecto.Migrator.up(Repo, version, migration, @options))

  defp count(sql), do: Repo.query!(sql).rows |> hd() |> hd()

  defp tables,
    do:
      count("SELECT count(*) FROM information_schema.tables WHERE table_name = 'change_requests'")

  defp columns,
    do:
      count(
        "SELECT count(*) FROM information_schema.columns " <>
          "WHERE table_name = 'artifact_versions' AND column_name = 'change_request_id'"
      )

  # Whether the key of `artifact_versions` to its change request is validated; nil for no
  # key.
  defp validated? do
    case Repo.query!(
           "SELECT convalidated FROM pg_constraint " <>
             "WHERE conname = 'artifact_versions_change_request_id_fkey'"
         ).rows do
      [[validated?]] -> validated?
      [] -> nil
    end
  end

  # A `change_request` entry for `version` in the feed of `adapter`, at `path`: its number.
  defp entry!(adapter, version, path) do
    {:ok, seq} =
      Repo.transact(fn ->
        Feed.append(adapter, %{
          kind: "change_request",
          change_request_id: version.public_id,
          change_kind: "pull-request",
          target: %{
            "collection" => "example/shop",
            "address" => %{"system" => "forge.example.com", "path" => path}
          },
          title: "Keep the sale price in the basket",
          text: "",
          handed_over: false,
          data: %{}
        })
      end)

    {1, _rows} =
      Repo.update_all(from(v in Version, where: v.id == ^version.id), set: [delivery_seq: seq])

    seq
  end

  defp reply(n) do
    %{
      "action" => "created",
      "address" => %{"url" => "https://forge.example.com/p/#{n}", "ref" => "##{n}"}
    }
  end

  defp row_of(version), do: Repo.get!(Version, version.id).change_request_id

  # The constraints of `table` that are not validated.
  defp not_validated(table) do
    Repo.query!(
      "SELECT conname FROM pg_constraint WHERE conrelid = $1::text::regclass AND NOT convalidated " <>
        "ORDER BY conname",
      [table]
    ).rows
    |> List.flatten()
  end

  # Whether `column` of `table` takes NULL; nil for no column.
  defp nullable?(table, column) do
    case Repo.query!(
           "SELECT is_nullable FROM information_schema.columns " <>
             "WHERE table_name = $1 AND column_name = $2",
           [table, column]
         ).rows do
      [[answer]] -> answer == "YES"
      [] -> nil
    end
  end

  defp match_of(constraint) do
    [[match]] =
      Repo.query!("SELECT confmatchtype FROM pg_constraint WHERE conname = $1", [constraint]).rows

    match
  end

  test "the table, the column and its key go down and come back up, validated" do
    assert {tables(), columns(), validated?()} == {1, 1, true}

    # The later migrations change these tables, so they go down first.
    for migration <- Enum.reverse(@later), do: down!(migration)

    down!(@validate)
    assert validated?() == true
    down!(@link)
    assert {tables(), columns(), validated?()} == {1, 0, nil}
    down!(@facts)
    down!(@table)
    assert tables() == 0

    up!(@table)
    up!(@facts)
    up!(@link)
    assert {tables(), columns(), validated?()} == {1, 1, false}
    up!(@validate)
    assert validated?() == true

    for migration <- @later, do: up!(migration)
    assert not_validated("change_requests") ++ not_validated("work_item_facts") == []
    assert not_validated("work_items") ++ not_validated("dispatch_runs") == []
  end

  test "the seen shape goes down, with its rows, and comes back up, validated" do
    work_item = work_item_fixture(scope_fixture())
    run = change_request_fixture(work_item, external_ref: "#1")
    seen = seen_change_request_fixture(work_item.organisation_id)

    link = fn change_request ->
      Repo.insert!(%Link{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        change_request_id: change_request.id,
        evidence: :recorded
      })
    end

    fact = fn change_request ->
      Repo.insert!(%Fact{
        organisation_id: change_request.organisation_id,
        workspace_id: change_request.workspace_id,
        work_item_id: change_request.work_item_id,
        change_request_id: change_request.id,
        kind: "change.conflicted",
        key: "1",
        state: :open,
        summary: "Conflicts with main",
        reported_at: ~U[2026-11-21 10:00:00.000000Z]
      })
    end

    link.(seen)
    of_run = fact.(run)
    fact.(seen)

    down!(@fact_validate)
    assert not_validated("work_item_facts") == []
    down!(@fact_shape)

    # The record of the seen row went, and the run's stayed.
    assert Repo.query!("SELECT id FROM work_item_facts").rows == [[Ecto.UUID.dump!(of_run.id)]]
    assert nullable?("work_item_facts", "url") == nil
    assert nullable?("work_item_facts", "workspace_id") == false
    assert match_of("work_item_facts_workspace_id_fkey") == "f"

    down!(@links)
    assert Repo.query!("SELECT to_regclass('change_request_links')").rows == [[nil]]

    # The keys of the runs of the queue and of the work items to a change request need an
    # index of the seen shape.
    down!(@named_validate)
    down!(@named)
    assert nullable?("dispatch_runs", "named_change_request_id") == nil
    down!(@source_validate)
    assert not_validated("work_items") == []
    down!(@source)
    assert nullable?("work_items", "source_change_request_id") == nil

    down!(@seen_validate)
    assert not_validated("change_requests") == []
    down!(@seen)

    assert Repo.query!("SELECT id, origin FROM change_requests").rows ==
             [[Ecto.UUID.dump!(run.id), "run"]]

    assert nullable?("change_requests", "title") == nil
    assert nullable?("change_requests", "work_item_id") == false
    assert nullable?("change_requests", "workspace_id") == false
    assert match_of("change_requests_workspace_id_fkey") == "f"

    assert %Postgrex.Error{postgres: %{constraint: "change_requests_origin_check"}} =
             catch_error(
               Repo.query!("UPDATE change_requests SET origin = 'seen'", [], mode: :savepoint)
             )

    up!(@seen)

    assert not_validated("change_requests") ==
             ~w(change_requests_origin_check change_requests_origin_work_item_check
                change_requests_seen_check change_requests_seen_fields_check
                change_requests_workspace_id_fkey)

    assert match_of("change_requests_workspace_id_fkey") == "s"
    assert nullable?("change_requests", "work_item_id")
    up!(@seen_validate)
    assert not_validated("change_requests") == []

    up!(@source)

    assert not_validated("work_items") ==
             ~w(work_items_source_change_request_id_fkey work_items_test_check)

    up!(@source_validate)
    assert not_validated("work_items") == []

    up!(@named)

    assert not_validated("dispatch_runs") ==
             ~w(dispatch_runs_end_cause_check dispatch_runs_named_change_request_id_fkey
                dispatch_runs_result_outcome_check dispatch_runs_result_outcome_error_check)

    assert not_validated("dispatches") == ~w(dispatches_end_cause_check)
    up!(@named_validate)
    assert not_validated("dispatch_runs") ++ not_validated("dispatches") == []

    up!(@links)
    up!(@fact_shape)

    assert not_validated("work_item_facts") ==
             ~w(work_item_facts_subject_check work_item_facts_url_check
                work_item_facts_workspace_check work_item_facts_workspace_id_fkey)

    assert match_of("work_item_facts_workspace_id_fkey") == "s"
    up!(@fact_validate)
    assert not_validated("work_item_facts") == []

    # The tables take a seen row, its link and its record again, and the run's row is as
    # it was.
    again = seen_change_request_fixture(work_item.organisation_id)
    link.(again)
    assert %Fact{work_item_id: nil, workspace_id: nil} = fact.(again)
    assert %ChangeRequest{origin: :run, title: nil, links: nil} = Repo.get!(ChangeRequest, run.id)
  end

  test "a record's subject, workspace and url are checked" do
    work_item = work_item_fixture(scope_fixture())
    seen = seen_change_request_fixture(work_item.organisation_id)

    record = fn fields ->
      Repo.transact(
        fn ->
          {:ok,
           Repo.insert!(
             struct!(
               %Fact{
                 organisation_id: work_item.organisation_id,
                 workspace_id: work_item.workspace_id,
                 work_item_id: work_item.id,
                 kind: "ticket.change_linked",
                 key: "1",
                 state: :open,
                 summary: "Linked",
                 reported_at: ~U[2026-11-21 10:00:00.000000Z]
               },
               fields
             )
           )}
        end,
        mode: :savepoint
      )
    end

    refused = fn fields ->
      assert %Ecto.ConstraintError{constraint: constraint} = catch_error(record.(fields))

      constraint
    end

    assert {:ok, _fact} = record.(url: "https://forge.example.com/acme/shop/pull/8")

    assert refused.(kind: "case.replied", url: "https://forge.example.com/p/8") ==
             "work_item_facts_url_check"

    # Only a change request's record with no work item has no workspace.
    assert refused.(key: "2", workspace_id: nil) == "work_item_facts_workspace_check"

    assert refused.(key: "2", change_request_id: seen.id, workspace_id: nil) ==
             "work_item_facts_workspace_check"

    assert refused.(key: "2", work_item_id: nil, workspace_id: nil) ==
             "work_item_facts_subject_check"

    assert {:ok, _fact} =
             record.(key: "2", change_request_id: seen.id, work_item_id: nil, workspace_id: nil)
  end

  test "up gives each artifact one row for each place it was sent to, and every sent version points to the row of its place" do
    work_item = work_item_fixture(scope_fixture())
    adapter = bare_adapter_fixture()
    sent = [delivery_adapter_id: adapter.id, delivery_collection_ref: "example/shop"]

    # Three sent versions and one never sent. The newest ref is the second version's;
    # the newest url is the fourth's, whose reply has a url and no ref.
    shop = artifact_fixture(work_item, "pull-request", "main")

    first =
      version_fixture(
        shop,
        1,
        sent ++
          [
            delivery: :delivered,
            delivery_reply: reply(1),
            delivery_at: ~U[2026-11-21 10:00:00.000000Z]
          ]
      )

    second =
      version_fixture(
        shop,
        2,
        sent ++
          [
            delivery: :delivered,
            delivery_reply: reply(2),
            delivery_at: ~U[2026-11-22 10:00:00.000000Z]
          ]
      )

    refused = version_fixture(shop, 3, delivery: :failed, delivery_failure: :invalid)

    newest =
      version_fixture(
        shop,
        4,
        sent ++
          [
            delivery: :sent,
            delivery_reply: %{
              "action" => "updated",
              "address" => %{"url" => "https://forge.example.com/p/2/files"}
            },
            delivery_at: ~U[2026-11-23 10:00:00.000000Z]
          ]
      )

    entry!(adapter, first, "example/old-shop")
    entry!(adapter, newest, "example/shop")

    # An artifact whose version was never sent.
    unsent = artifact_fixture(work_item, "pull-request", "unsent")
    waiting = version_fixture(unsent, 1)

    # A later artifact whose reply has the ref of the first artifact's row, and one sent
    # before entries had numbers, with no reply and no `delivery_at`.
    twin = artifact_fixture(work_item, "pull-request", "twin")

    reused =
      version_fixture(
        twin,
        1,
        sent ++
          [
            delivery: :delivered,
            delivery_reply: reply(2),
            delivery_at: ~U[2026-11-24 10:00:00.000000Z]
          ]
      )

    early = artifact_fixture(work_item, "pull-request", "early")

    bare =
      version_fixture(early, 1,
        delivery: :sent,
        delivery_collection_ref: "example/docs",
        inserted_at: ~U[2026-11-19 09:00:00.000000Z]
      )

    # Two artifacts whose adapter is gone, with one ref: the unique index takes both.
    gone =
      for name <- ["gone-1", "gone-2"] do
        work_item
        |> artifact_fixture("pull-request", name)
        |> version_fixture(1,
          delivery: :delivered,
          delivery_collection_ref: "example/shop",
          delivery_reply: reply(7),
          delivery_at: ~U[2026-11-25 10:00:00.000000Z]
        )
      end

    # An artifact sent to two collections: versions 1 and 3 to one, version 2 to the
    # other, whose reply is the newest of the three.
    moved = artifact_fixture(work_item, "pull-request", "moved")

    [here_1, there, here_3] =
      for {number, collection, day} <- [
            {1, "example/stock", 26},
            {2, "example/prices", 28},
            {3, "example/stock", 27}
          ] do
        version_fixture(
          moved,
          number,
          delivery: :delivered,
          delivery_adapter_id: adapter.id,
          delivery_collection_ref: collection,
          delivery_reply: reply(30 + number),
          delivery_at: DateTime.new!(Date.new!(2026, 11, day), ~T[10:00:00.000000])
        )
      end

    entry!(adapter, there, "example/prices")
    entry!(adapter, here_3, "example/stock")

    down!(@validate)
    down!(@link)
    assert count("SELECT count(*) FROM change_requests") == 0
    up!(@link)
    up!(@validate)

    assert Repo.aggregate(ChangeRequest, :count) == 7

    # Each collection has a row, with the address, path and first send of its versions.
    assert row_of(here_1) == row_of(here_3)
    assert row_of(there) != row_of(here_3)

    assert %{
             collection: "example/stock",
             path: "example/stock",
             external_ref: "#33",
             url: "https://forge.example.com/p/33",
             opened_at: ~U[2026-11-26 10:00:00.000000Z],
             state: :open
           } = Repo.get!(ChangeRequest, row_of(here_3))

    assert %{
             collection: "example/prices",
             path: "example/prices",
             external_ref: "#32",
             url: "https://forge.example.com/p/32",
             opened_at: ~U[2026-11-28 10:00:00.000000Z],
             state: :open
           } = Repo.get!(ChangeRequest, row_of(there))

    for version <- gone do
      assert %{adapter_id: nil, external_ref: "#7", url: "https://forge.example.com/p/7"} =
               Repo.get!(ChangeRequest, row_of(version))
    end

    row = Repo.get!(ChangeRequest, row_of(newest))
    assert row_of(first) == row.id
    assert row_of(second) == row.id
    assert row_of(refused) == nil
    assert row_of(waiting) == nil

    assert %{
             origin: :run,
             state: :open,
             ended_at: nil,
             handed_over_reported: false,
             collection: "example/shop",
             path: "example/shop",
             external_ref: "#2",
             url: "https://forge.example.com/p/2/files",
             opened_at: ~U[2026-11-21 10:00:00.000000Z]
           } = row

    assert {row.adapter_id, row.work_item_id, row.workspace_id, row.organisation_id} ==
             {adapter.id, work_item.id, work_item.workspace_id, work_item.organisation_id}

    # The row opened later keeps no ref and no url; its version keeps its reply.
    later = Repo.get!(ChangeRequest, row_of(reused))
    assert later.id != row.id
    assert %{external_ref: nil, url: nil, path: nil, collection: "example/shop"} = later
    assert Repo.get!(Version, reused.id).delivery_reply == reply(2)

    assert %{
             adapter_id: nil,
             collection: "example/docs",
             path: nil,
             external_ref: nil,
             url: nil,
             opened_at: ~U[2026-11-19 09:00:00.000000Z]
           } = Repo.get!(ChangeRequest, row_of(bare))

    ids = Repo.all(from c in ChangeRequest, select: c.public_id)
    assert length(Enum.uniq(ids)) == 7
    assert Enum.all?(ids, &Apiary.PublicId.valid?("cr", &1))

    # A second run of the migration makes each row once.
    down!(@validate)
    down!(@link)
    up!(@link)
    up!(@validate)
    assert Repo.aggregate(ChangeRequest, :count) == 7
    assert row_of(here_1) == row_of(here_3)
    assert row_of(there) != row_of(here_3)
  end
end

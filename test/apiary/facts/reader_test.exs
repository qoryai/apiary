defmodule Apiary.Facts.ReaderTest do
  # The open facts of a work item that are stored outside a run: the adapter's open
  # records on its open change requests, a member's feedback, and the process each
  # starts.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  import Apiary.DeliveryFixtures,
    only: [change_request_fixture: 2, seen_change_request_fixture: 2]

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures, only: [work_item_fixture: 1]

  alias Apiary.Facts.{Fact, Reader}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Processes
  alias Apiary.StagesFixtures
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @conflicts %{
    "id" => "resolve-conflicts",
    "workflow" => "resolve-conflicts",
    "when" => %{"event" => "change.conflicted"}
  }
  @feedback %{
    "id" => "triage-review",
    "workflow" => "triage-review",
    "when" => %{"feedback" => "new"}
  }

  @ended ~U[2026-12-01 09:45:00.000000Z]

  setup do
    %{scope: scope} = sign_up_fixture()
    work_item = work_item_fixture(scope)

    Repo.update_all(from(n in Node, where: n.id == ^work_item.adapter_id),
      set: [event_kinds: [%{"kind" => "change.conflicted", "label" => "Conflicts"}]]
    )

    %{scope: scope, work_item: work_item}
  end

  # The workspace's processes that start besides at take in, one per entry.
  defp starts(work_item, entries),
    do: StagesFixtures.starts_fixture(workspace(work_item), entries)

  # The process made of the entry `id`, as a fact names it.
  defp entry(work_item, id) do
    process = StagesFixtures.start_id(id)

    work_item
    |> workspace()
    |> Processes.current()
    |> Processes.start_entries()
    |> Enum.find(&(&1["id"] == process))
  end

  defp workspace(work_item), do: Repo.get!(Workspace, work_item.workspace_id)

  defp record(change_request, kind, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Fact{
          organisation_id: change_request.organisation_id,
          workspace_id: change_request.workspace_id,
          adapter_id: Keyword.get(attrs, :adapter_id, change_request.adapter_id),
          change_request_id: change_request.id,
          work_item_id: change_request.work_item_id,
          kind: kind,
          key: "9a8b7c6d5e4f",
          state: :open,
          summary: "The change has conflicts with main.",
          reported_at: ~U[2026-12-01 09:30:00.000000Z]
        },
        Keyword.delete(attrs, :adapter_id)
      )
    )
  end

  defp change_request(work_item, attrs \\ []),
    do: change_request_fixture(work_item, [adapter_id: work_item.adapter_id] ++ attrs)

  test "with no open fact, the records are the only read", %{work_item: work_item} do
    parent = self()
    handler = "facts-reader-queries-#{System.unique_integer()}"

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measurements, %{query: query}, _config ->
        if self() == parent, do: send(parent, {:query, query})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert Reader.open(work_item) == []
    assert_received {:query, query}
    assert query =~ "work_item_facts"
    refute_received {:query, _other}
  end

  test "a work item with no change request has no fact", %{work_item: work_item} do
    starts(work_item, [@conflicts, @feedback])
    assert Reader.open(work_item) == []
    assert Reader.open(work_item, feedback: false) == []
  end

  test "an adapter's open record alone, with its label and its entry", %{work_item: work_item} do
    starts(work_item, [@conflicts, @feedback])
    record = record(change_request(work_item), "change.conflicted")

    assert Reader.open(work_item) == [
             %{
               id: record.id,
               kind: "change.conflicted",
               key: "9a8b7c6d5e4f",
               summary: "The change has conflicts with main.",
               reported_at: ~U[2026-12-01 09:30:00.000000Z],
               opened_at: record.updated_at,
               label: "Conflicts",
               entry: entry(work_item, "resolve-conflicts"),
               entry_id: StagesFixtures.start_id("resolve-conflicts"),
               handled_on: nil
             }
           ]
  end

  test "feedback alone is one fact with no key", %{work_item: work_item} do
    starts(work_item, [@conflicts, @feedback])

    assert Reader.open(work_item, feedback: true) == [
             %{
               id: nil,
               kind: "feedback",
               key: nil,
               summary: nil,
               reported_at: nil,
               opened_at: nil,
               label: nil,
               entry: entry(work_item, "triage-review"),
               entry_id: StagesFixtures.start_id("triage-review"),
               handled_on: nil
             }
           ]
  end

  test "feedback that no entry names has no entry", %{work_item: work_item} do
    starts(work_item, [@conflicts])

    assert [%{kind: "feedback", entry: nil, entry_id: nil}] =
             Reader.open(work_item, feedback: true)
  end

  test "both sources together: the records, then the feedback", %{work_item: work_item} do
    starts(work_item, [@conflicts, @feedback])
    record(change_request(work_item), "change.conflicted")

    conflicts = StagesFixtures.start_id("resolve-conflicts")
    feedback = StagesFixtures.start_id("triage-review")

    assert [
             %{kind: "change.conflicted", entry_id: ^conflicts},
             %{kind: "feedback", entry_id: ^feedback}
           ] = Reader.open(work_item, feedback: true)
  end

  test "a cleared record is not open", %{work_item: work_item} do
    starts(work_item, [@conflicts])
    record(change_request(work_item), "change.conflicted", state: :cleared)
    assert Reader.open(work_item) == []
  end

  test "a handled record says when a session handled it", %{work_item: work_item} do
    starts(work_item, [@conflicts])
    handled_at = ~U[2026-12-01 10:00:00.000000Z]
    record(change_request(work_item), "change.conflicted", handled_at: handled_at)
    assert [%{handled_on: ^handled_at}] = Reader.open(work_item)
  end

  test "a kind that no entry names, and that the adapter does not list, has no entry and no label",
       %{work_item: work_item} do
    starts(work_item, [@conflicts])
    record(change_request(work_item), "change.out_of_date")

    assert [%{kind: "change.out_of_date", label: nil, entry: nil, entry_id: nil}] =
             Reader.open(work_item)
  end

  test "a record whose adapter is gone has no label", %{work_item: work_item} do
    starts(work_item, [@conflicts])
    record(change_request(work_item), "change.conflicted", adapter_id: nil)
    conflicts = StagesFixtures.start_id("resolve-conflicts")
    assert [%{label: nil, entry_id: ^conflicts}] = Reader.open(work_item)
  end

  test "two keys of one kind are two facts of one entry, oldest first", %{work_item: work_item} do
    starts(work_item, [@conflicts])
    change_request = change_request(work_item)

    record(change_request, "change.conflicted",
      key: "second",
      reported_at: ~U[2026-12-01 10:00:00.000000Z]
    )

    record(change_request, "change.conflicted", key: "first")

    conflicts = StagesFixtures.start_id("resolve-conflicts")

    assert [
             %{key: "first", entry_id: ^conflicts},
             %{key: "second", entry_id: ^conflicts}
           ] = Reader.open(work_item)
  end

  test "a change.base_failed or change.review_commented record is never listed",
       %{work_item: work_item} do
    starts(work_item, [
      @conflicts,
      %{"id" => "base", "when" => %{"event" => "change.base_failed"}},
      %{"id" => "comments", "when" => %{"event" => "change.review_commented"}}
    ])

    change_request = change_request(work_item)
    record(change_request, "change.base_failed")

    record(change_request, "change.review_commented",
      comment_author_name: "Robin",
      comment_text: "Rename this function.",
      comment_url: "https://forge.example/shop/changes/7#note-1"
    )

    assert Reader.open(work_item) == []
  end

  test "the records of an accepted or closed change request are not listed",
       %{work_item: work_item} do
    starts(work_item, [@conflicts])
    record(change_request(work_item, state: :accepted, ended_at: @ended), "change.conflicted")
    record(change_request(work_item, state: :closed, ended_at: @ended), "change.conflicted")
    open = record(change_request(work_item), "change.conflicted")

    assert [%{id: id}] = Reader.open(work_item)
    assert id == open.id
  end

  test "a record about the work item alone, or about a place, is not listed",
       %{work_item: work_item} do
    starts(work_item, [@conflicts])
    other = change_request(work_item)
    record(other, "change.conflicted", change_request_id: nil)

    place =
      Repo.one!(
        from c in Apiary.Adapters.Collection,
          where: c.adapter_id == ^work_item.adapter_id,
          select: c.id
      )

    record(other, "change.conflicted",
      change_request_id: nil,
      work_item_id: nil,
      collection_id: place
    )

    assert Reader.open(work_item) == []
  end

  test "a record of another work item of the workspace is not listed",
       %{scope: scope, work_item: work_item} do
    starts(work_item, [@conflicts])
    other = work_item_fixture(scope)
    assert other.workspace_id == work_item.workspace_id
    record(change_request(other), "change.conflicted", key: "other")
    record = record(change_request(work_item), "change.conflicted")

    assert [%{id: id}] = Reader.open(work_item)
    assert id == record.id
  end

  test "a record matches an entry with no workflow", %{work_item: work_item} do
    starts(work_item, [%{"id" => "out-of-date", "when" => %{"event" => "change.out_of_date"}}])
    record(change_request(work_item), "change.out_of_date")
    entry = entry(work_item, "out-of-date")
    refute Map.has_key?(entry, "workflow")

    id = StagesFixtures.start_id("out-of-date")
    assert [%{kind: "change.out_of_date", entry: ^entry, entry_id: ^id}] = Reader.open(work_item)
  end

  test "the records of two open change requests are listed together, oldest first",
       %{work_item: work_item} do
    starts(work_item, [@conflicts])

    record(change_request(work_item), "change.conflicted",
      key: "second",
      reported_at: ~U[2026-12-01 10:00:00.000000Z]
    )

    record(change_request(work_item, collection: "example/docs"), "change.conflicted",
      key: "first"
    )

    assert [%{key: "first"}, %{key: "second"}] = Reader.open(work_item)
  end

  test "the records of the change request the work item was taken in from are listed, while it is open",
       %{work_item: work_item} do
    starts(work_item, [@conflicts])

    source =
      seen_change_request_fixture(work_item.organisation_id, adapter_id: work_item.adapter_id)

    Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
      set: [source_change_request_id: source.id, item_id: nil, external_ref: nil]
    )

    work_item = Apiary.Stages.at_row(Repo.reload!(work_item))

    record =
      record(source, "change.conflicted",
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id
      )

    conflicts = StagesFixtures.start_id("resolve-conflicts")
    assert [%{id: id, entry_id: ^conflicts}] = Reader.open(work_item)
    assert id == record.id

    Repo.update_all(from(c in Apiary.ChangeRequests.ChangeRequest, where: c.id == ^source.id),
      set: [state: :closed, ended_at: @ended]
    )

    assert Reader.open(work_item) == []
  end
end

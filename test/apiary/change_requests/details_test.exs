defmodule Apiary.ChangeRequests.DetailsTest do
  # A work item's change requests as its page lists them
  # (`Apiary.ChangeRequests.for_details/1`): only those with a url, one group for each
  # adapter and collection, the newest group and the newest line first, ended ones too;
  # the heading from the path, else the collection's title, else none; the slots from
  # the open records; and handed over from the entry last written.
  use Apiary.DataCase, async: true

  import Apiary.DeliveryFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures, only: [work_item_fixture: 2, source_collection_fixture: 3]

  alias Apiary.ChangeRequests
  alias Apiary.Facts.Fact

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    %{adapter: adapter} = connectable_adapter_fixture()
    {connection, _nonce} = connection_fixture(scope, adapter, :connected)
    work_item = work_item_fixture(scope, connection_id: connection.id)
    %{scope: scope, adapter: adapter, connection: connection, work_item: work_item}
  end

  defp row(ctx, ref, attrs) do
    change_request_fixture(
      ctx.work_item,
      Keyword.merge(
        [
          adapter_id: ctx.adapter.id,
          external_ref: ref,
          url: ref && "https://code.example.com/example/shop/pull/#{ref}",
          path: "example/shop"
        ],
        attrs
      )
    )
  end

  defp fact(row, kind, state \\ :open) do
    Repo.insert!(%Fact{
      organisation_id: row.organisation_id,
      workspace_id: row.workspace_id,
      adapter_id: row.adapter_id,
      change_request_id: row.id,
      work_item_id: row.work_item_id,
      kind: kind,
      key: "k",
      state: state,
      summary: "A line.",
      reported_at: ~U[2026-11-20 10:00:00.000000Z]
    })
  end

  defp refs(groups), do: Enum.map(groups, &{&1.heading, Enum.map(&1.lines, fn l -> l.ref end)})

  test "no group for a work item with no change request, or with none that has a url", ctx do
    assert ChangeRequests.for_details(ctx.work_item) == []
    row(ctx, nil, [])
    assert ChangeRequests.for_details(ctx.work_item) == []
  end

  test "groups by place, the newest group and the newest line first; ended ones stay", ctx do
    row(ctx, "24",
      opened_at: ~U[2026-11-20 09:00:00.000000Z],
      state: :accepted,
      ended_at: ~U[2026-11-20 12:00:00.000000Z]
    )

    row(ctx, "31", opened_at: ~U[2026-11-22 09:00:00.000000Z])

    row(ctx, "8",
      collection: "example/payments",
      path: "example/payments",
      opened_at: ~U[2026-11-21 09:00:00.000000Z],
      state: :closed,
      ended_at: ~U[2026-11-21 12:00:00.000000Z]
    )

    row(ctx, nil, opened_at: ~U[2026-11-23 09:00:00.000000Z])
    groups = ChangeRequests.for_details(ctx.work_item)

    assert refs(groups) == [{"example/shop", ["31", "24"]}, {"example/payments", ["8"]}]
    assert [%{lines: [open, accepted]}, %{lines: [closed]}] = groups
    assert open.state == :open
    assert open.url == "https://code.example.com/example/shop/pull/31"
    assert open.id =~ ~r/^cr_/
    assert accepted.state == :accepted
    assert closed.state == :closed
  end

  test "a line with a url and no ref", ctx do
    row(ctx, nil, url: "https://code.example.com/example/shop/pull/9")

    assert [%{lines: [%{ref: nil, url: "https://code.example.com/example/shop/pull/9"}]}] =
             ChangeRequests.for_details(ctx.work_item)
  end

  test "the heading: the path, else the collection's title, else none", ctx do
    source_collection_fixture(ctx.scope, ctx.connection, %{external_ref: "Q_1", title: "Returns"})
    row(ctx, "1", collection: "Q_1", path: nil, opened_at: ~U[2026-11-23 09:00:00.000000Z])
    row(ctx, "2", collection: "Q_2", path: nil, opened_at: ~U[2026-11-22 09:00:00.000000Z])
    row(ctx, "3", collection: "Q_3", opened_at: ~U[2026-11-21 09:00:00.000000Z])

    assert refs(ChangeRequests.for_details(ctx.work_item)) ==
             [{"Returns", ["1"]}, {nil, ["2"]}, {"example/shop", ["3"]}]
  end

  test "the title of a live collection before an ended one's", ctx do
    for {title, ended_at} <- [
          {"Ended later", ~U[2026-11-22 09:00:00.000000Z]},
          {"Live", nil},
          {"Ended first", ~U[2026-11-21 09:00:00.000000Z]}
        ] do
      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "Q_1",
        title: title,
        ended_at: ended_at,
        ended_reason: ended_at && :not_listed
      })
    end

    row(ctx, "1", collection: "Q_1", path: nil)
    assert refs(ChangeRequests.for_details(ctx.work_item)) == [{"Live", ["1"]}]
  end

  test "with only ended collections, the title of the one that ended last", ctx do
    for {title, ended_at} <- [
          {"Ended first", ~U[2026-11-21 09:00:00.000000Z]},
          {"Ended last", ~U[2026-11-23 09:00:00.000000Z]},
          {"Ended between", ~U[2026-11-22 09:00:00.000000Z]}
        ] do
      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "Q_1",
        title: title,
        ended_at: ended_at,
        ended_reason: ended_at && :not_listed
      })
    end

    row(ctx, "1", collection: "Q_1", path: nil)
    assert refs(ChangeRequests.for_details(ctx.work_item)) == [{"Ended last", ["1"]}]
  end

  test "another organisation's collection gives no title", ctx do
    %{scope: other} = sign_up_fixture()
    {connection, _nonce} = connection_fixture(other, ctx.adapter, :connected)
    source_collection_fixture(other, connection, %{external_ref: "Q_1", title: "Theirs"})
    row(ctx, "1", collection: "Q_1", path: nil)

    assert refs(ChangeRequests.for_details(ctx.work_item)) == [{nil, ["1"]}]
  end

  test "the slots are of the row's open records", ctx do
    one = row(ctx, "1", opened_at: ~U[2026-11-23 09:00:00.000000Z])
    two = row(ctx, "2", opened_at: ~U[2026-11-22 09:00:00.000000Z])
    fact(one, "change.conflicted")
    fact(one, "change.checks_failed")
    fact(one, "change.out_of_date")
    fact(two, "change.checks_running", :cleared)

    assert [%{lines: [first, second]}] = ChangeRequests.for_details(ctx.work_item)
    assert %{state: :conflicts, checks: :failing, behind: true} = first
    assert %{state: :open, checks: nil, behind: false} = second
  end

  test "handed over is the value last written, not what the adapter reported", ctx do
    written = row(ctx, "1", opened_at: ~U[2026-11-23 09:00:00.000000Z])

    reported =
      row(ctx, "2", opened_at: ~U[2026-11-22 09:00:00.000000Z], handed_over_reported: true)

    artifact = artifact_fixture(ctx.work_item, "pull-request", "t-1")

    # The newest version with an entry counts: version 3 has none.
    for {number, seq, handed_over} <- [{1, 1, false}, {2, 2, true}, {3, nil, false}] do
      version_fixture(artifact, number,
        change_request_id: written.id,
        delivery_seq: seq,
        delivery_handed_over: handed_over
      )
    end

    other = artifact_fixture(ctx.work_item, "pull-request", "t-2")

    version_fixture(other, 1,
      change_request_id: reported.id,
      delivery_seq: 3,
      delivery_handed_over: false
    )

    assert [%{lines: [%{ref: "1", state: :handed_over}, %{ref: "2", state: :open}]}] =
             ChangeRequests.for_details(ctx.work_item)
  end
end

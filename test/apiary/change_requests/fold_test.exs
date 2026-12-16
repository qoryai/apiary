defmodule Apiary.ChangeRequests.FoldTest do
  # The fold of a seen change request into the one of a run, when the run's gets the
  # address that the seen one has (`Apiary.ChangeRequests.addressed/2` and `folded/1`).
  use Apiary.DataCase, async: true

  import Apiary.AccountsFixtures, only: [user_fixture: 0]
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{ChangeRequests, WorkItems}
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Facts.Fact
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  @ticket "https://tickets.example.com/t/2"
  @reply %{"ref" => "34", "url" => "https://code.example.com/p/34?from=reply"}
  @ended_at ~U[2026-12-01 10:00:00.000000Z]

  # A work item whose run opened a change request that has no address yet, a second work
  # item of the workspace, and the change request as the adapter reported it.
  setup do
    %{scope: scope} = sign_up_fixture()
    code = ticket_connection_fixture(scope)
    source_collection_fixture(scope, code, %{external_ref: "R_code"})
    [work_item, other] = for _n <- 1..2, do: work_item_fixture(scope)
    place = [adapter_id: code.adapter_id, collection: "R_code"]
    run = change_request_fixture(work_item, [path: "example/shop"] ++ place)

    seen =
      seen_change_request_fixture(
        scope.organisation.id,
        [
          external_ref: "34",
          url: "https://code.example.com/p/34",
          links: [@ticket],
          urls: ["https://code.example.com/p/1"],
          texts: ["sale-price"],
          write_path: "sale-price",
          base_ref: "main",
          author_name: "Dana Example",
          created_at: ~U[2026-11-19 08:30:00Z],
          body: "Keeps the sale price.",
          body_format: "markdown",
          state: :accepted,
          ended_at: @ended_at
        ] ++ place
      )

    %{scope: scope, work_item: work_item, other: other, place: place, run: run, seen: seen}
  end

  defp record!(row, kind, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Fact{
          organisation_id: row.organisation_id,
          workspace_id: row.workspace_id,
          work_item_id: row.work_item_id,
          change_request_id: row.id,
          adapter_id: row.adapter_id,
          kind: kind,
          key: "k-1",
          state: :open,
          summary: "As reported.",
          reported_at: ~U[2026-12-01 09:30:00.000000Z]
        },
        attrs
      )
    )
  end

  defp link!(row, work_item, attrs) do
    Repo.insert!(
      struct!(
        %Link{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          change_request_id: row.id
        },
        attrs
      )
    )
  end

  defp folded!(run, address \\ @reply) do
    assert ChangeRequests.addressed(run.id, address) == {:folded, run.id}
    Repo.get!(ChangeRequest, run.id)
  end

  test "the run's row takes what the adapter reported, and the seen row is deleted", ctx do
    row = folded!(ctx.run)
    assert Repo.get(ChangeRequest, ctx.seen.id) == nil

    reported = [:external_ref, :title, :change_kind, :links, :urls, :texts, :seen_at]
    assert Map.take(row, reported) == Map.take(ctx.seen, reported)

    path_and_text = [:write_path, :base_ref, :author_name, :created_at, :body, :body_format]
    with_body = from c in ChangeRequest, select_merge: %{body: c.body}
    row_with_body = Repo.get!(with_body, row.id)
    assert Map.take(row_with_body, path_and_text) == Map.take(ctx.seen, path_and_text)
    assert %{origin: :run, state: :accepted, ended_at: @ended_at} = row

    # What is the run's stays, with the address of the reply.
    kept = [:public_id, :work_item_id, :workspace_id, :path, :opened_at]
    assert Map.take(row, kept) == Map.take(ctx.run, kept)
    assert row.url == @reply["url"]
  end

  # The states of the run's row and the seen row, and whose state stays.
  for {run, seen, kept} <- [
        {:open, :open, :run},
        {:open, :closed, :seen},
        {:open, :accepted, :seen},
        {:closed, :open, :run},
        {:closed, :accepted, :seen},
        {:accepted, :open, :run},
        {:accepted, :closed, :run}
      ] do
    @tag states: %{run: run, seen: seen}, kept: kept
    test "of a run's #{run} and a seen #{seen}, the more final stays, with its end", ctx do
      ended_at = fn side ->
        ends = %{run: ~U[2026-12-01 11:00:00.000000Z], seen: ~U[2026-12-01 12:00:00.000000Z]}
        if ctx.states[side] != :open, do: ends[side]
      end

      for side <- [:run, :seen] do
        Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx[side].id),
          set: [state: ctx.states[side], ended_at: ended_at.(side)]
        )
      end

      row = folded!(ctx.run)
      assert {row.state, row.ended_at} == {ctx.states[ctx.kept], ended_at.(ctx.kept)}
    end
  end

  test "a reply with a ref and no url takes the seen row's url", ctx do
    assert folded!(ctx.run, %{"ref" => "34"}).url == ctx.seen.url
  end

  test "the seen row's records move, but one of a kind and key that the run's row has", ctx do
    moved = record!(ctx.seen, "change.conflicted")
    other_key = record!(ctx.seen, "change.checks_failed", key: "k-2")
    dropped = record!(ctx.seen, "change.checks_failed", state: :cleared)
    kept = record!(ctx.run, "change.checks_failed")
    handed_over = record!(ctx.seen, "change.handed_over")

    row = folded!(ctx.run)

    assert Repo.get(Fact, dropped.id) == nil
    assert Repo.get!(Fact, kept.id).state == :open

    for %{id: id} <- [moved, other_key, handed_over] do
      assert %Fact{change_request_id: run_id, work_item_id: of, workspace_id: workspace_id} =
               Repo.get!(Fact, id)

      assert {run_id, of, workspace_id} ==
               {row.id, ctx.work_item.id, ctx.work_item.workspace_id}
    end

    # `handed_over_reported` follows the records that the row now has.
    assert row.handed_over_reported
  end

  test "a Start a run that waits on a comment of the seen row loses its mark; a started one keeps it",
       ctx do
    acted = ~U[2026-12-01 09:40:00.000000Z]
    mark = [acted_by_id: user_fixture().id, acted_at: acted, acted_work_item_id: ctx.other.id]
    waiting = record!(ctx.seen, "change.review_commented", [key: "c-1"] ++ mark)

    %{dispatch_run: run} = explore_run_fixture(ctx.other)

    started =
      record!(
        ctx.seen,
        "change.review_commented",
        [key: "c-2", acted_dispatch_run_id: run.id] ++ mark
      )

    folded!(ctx.run)

    assert %Fact{acted_at: nil, acted_by_id: nil, acted_work_item_id: nil} =
             Repo.get!(Fact, waiting.id)

    assert %Fact{acted_at: ^acted, acted_dispatch_run_id: run_id} = Repo.get!(Fact, started.id)
    assert run_id == run.id
  end

  test "the seen row's links move, but one to the run's work item", ctx do
    %{id: member} = user_fixture()
    third = work_item_fixture(ctx.scope)
    link!(ctx.seen, ctx.work_item, evidence: :member, removed_at: @ended_at)
    link!(ctx.seen, ctx.other, evidence: :key, removed_at: @ended_at, removed_by_id: member)
    link!(ctx.seen, third, evidence: :member, added_by_id: member)

    row = folded!(ctx.run)
    links = Map.new(Repo.all(Link), &{&1.work_item_id, &1})
    assert links |> Map.keys() |> Enum.sort() == Enum.sort([ctx.other.id, third.id])
    assert Enum.all?(Map.values(links), &(&1.change_request_id == row.id))

    assert %Link{evidence: :key, removed_at: @ended_at, removed_by_id: ^member} =
             links[ctx.other.id]

    assert %Link{evidence: :member, removed_at: nil, added_by_id: ^member} = links[third.id]
  end

  test "of two links to one work item, the strongest evidence and a removal mark stay", ctx do
    %{id: member} = user_fixture()
    link!(ctx.run, ctx.other, evidence: :key, removed_at: @ended_at, removed_by_id: member)
    link!(ctx.seen, ctx.other, evidence: :recorded)
    third = work_item_fixture(ctx.scope)
    link!(ctx.run, third, evidence: :member, added_by_id: member)
    link!(ctx.seen, third, evidence: :address)

    row = folded!(ctx.run)
    assert [_one, _two] = Repo.all(Link)

    assert %Link{evidence: :recorded, removed_at: @ended_at, removed_by_id: ^member} =
             Repo.get_by!(Link, change_request_id: row.id, work_item_id: ctx.other.id)

    assert %Link{evidence: :member, removed_at: nil, added_by_id: ^member} =
             Repo.get_by!(Link, change_request_id: row.id, work_item_id: third.id)
  end

  # The ids of every `:work_items_changed` message received.
  defp changed_work_items do
    receive do
      {:work_items_changed, ids} -> ids ++ changed_work_items()
    after
      0 -> []
    end
  end

  test "folded/1 matches the run's row again, and tells the workspace once", ctx do
    ticket =
      backlog_ticket_fixture(ctx.scope,
        connection: ticket_connection_fixture(ctx.scope),
        url: "https://tickets.example.com/t/3"
      )

    {:ok, work_item} = WorkItems.take_in(ctx.scope, ticket.public_id)

    {1, _rows} =
      Repo.update_all(from(c in ChangeRequest, where: c.id == ^ctx.seen.id),
        set: [links: [ticket.url]]
      )

    row = folded!(ctx.run)
    :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, ChangeRequests.topic(ctx.scope.workspace.id))
    :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, WorkItems.topic(ctx.scope.workspace.id))
    assert ChangeRequests.folded(row.id) == :ok

    assert [%Link{evidence: :recorded, change_request_id: id, work_item_id: of}] = Repo.all(Link)
    assert {id, of} == {row.id, work_item.id}

    {cr, wi} = {row.public_id, ctx.work_item.public_id}
    assert_received {:change_requests_changed, [^cr]}
    refute_received {:change_requests_changed, _ids}
    assert wi in changed_work_items()
  end

  test "the work item taken in from the seen row has the run's row as its source", ctx do
    work_item = source_work_item_fixture(ctx.scope, ctx.seen)

    run =
      change_request_fixture(
        work_item,
        ctx.place ++ [path: "example/shop", url: "https://code.example.com/p/33"]
      )

    row = folded!(run)
    assert Repo.get(ChangeRequest, ctx.seen.id) == nil

    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))
    assert work_item.source_change_request_id == row.id

    # It is the work item's once, and the work item's page lists it as its source alone.
    ids = %{row.id => [work_item.id]}
    of = ChangeRequests.work_items_of([row.id], ctx.scope.workspace.id)
    assert Map.new(of, fn {id, items} -> {id, Enum.map(items, & &1.id)} end) == ids
    assert ChangeRequests.for_details(work_item) == []
    assert ChangeRequests.folded(row.id) == :ok
  end

  # An undone work item keeps its source, so it holds the seen row as a live one does.
  for state <- [:exploring, :undone] do
    @tag state: state
    test "a seen row that another work item, #{state}, was taken in from folds into nothing",
         ctx do
      work_item = source_work_item_fixture(ctx.scope, ctx.seen)

      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [state: ctx.state])

      fact = record!(ctx.seen, "change.conflicted")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert ChangeRequests.addressed(ctx.run.id, @reply) == :ok
        end)

      assert log =~ "change_request=#{ctx.run.public_id} holder=#{ctx.seen.public_id}"
      assert %{url: nil, external_ref: nil, title: nil} = Repo.get!(ChangeRequest, ctx.run.id)
      assert Repo.get!(ChangeRequest, ctx.seen.id).external_ref == "34"
      assert Repo.get!(Fact, fact.id).change_request_id == ctx.seen.id

      assert Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)).source_change_request_id ==
               ctx.seen.id
    end
  end

  test "a run's row with the ref, and a seen row of another organisation, fold into nothing",
       ctx do
    %{scope: other} = sign_up_fixture()
    theirs = [organisation_id: other.organisation.id, external_ref: "35"]
    far = seen_change_request_fixture(other.organisation.id, ctx.place ++ theirs)
    taken = change_request_fixture(ctx.other, [external_ref: "36"] ++ ctx.place)

    for {ref, holder} <- [{"35", far}, {"36", taken}] do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert ChangeRequests.addressed(ctx.run.id, %{@reply | "ref" => ref}) == :ok
        end)

      assert log =~ "change_request=#{ctx.run.public_id} holder=#{holder.public_id}"
      assert %{url: nil, external_ref: nil, title: nil} = Repo.get!(ChangeRequest, ctx.run.id)
      assert Repo.get!(ChangeRequest, holder.id).external_ref == ref
    end
  end
end

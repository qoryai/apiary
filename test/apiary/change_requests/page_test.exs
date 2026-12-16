defmodule Apiary.ChangeRequests.PageTest do
  # The Change requests page's read (`Apiary.ChangeRequests.Page`): which change requests
  # are listed and to whom; each filter, alone and together, and a value it does not know;
  # each state against the slots that a row shows; the order, and the pager both ways;
  # and what a row shows: its work items, its comment, its collection and its words.
  use Apiary.DataCase, async: true

  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Page}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    connection = ticket_connection_fixture(scope)

    shop =
      source_collection_fixture(scope, connection, %{external_ref: "R_shop", title: "Shop"})

    pay =
      source_collection_fixture(scope, connection, %{external_ref: "R_pay", title: "Payments"})

    %{scope: scope, connection: connection, shop: shop, pay: pay}
  end

  # A work item of the adapter that the collections are of.
  defp work_item!(ctx) do
    work_item_fixture(ctx.scope,
      connection_id: ctx.connection.id,
      external_ref: "t-#{System.unique_integer([:positive])}"
    )
  end

  defp seen!(ctx, attrs \\ []) do
    seen_change_request_fixture(
      ctx.scope.organisation.id,
      Keyword.merge(
        [adapter_id: ctx.connection.adapter_id, collection: "R_shop", write_path: "fix"],
        attrs
      )
    )
  end

  defp run!(ctx, work_item, attrs \\ []) do
    change_request_fixture(
      work_item,
      Keyword.merge(
        [
          adapter_id: ctx.connection.adapter_id,
          collection: "R_shop",
          url: "https://code.example.com/example/shop/pull/31"
        ],
        attrs
      )
    )
  end

  defp link!(work_item, row, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Link{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          change_request_id: row.id,
          evidence: :key
        },
        attrs
      )
    )
  end

  defp fact!(row, kind, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Fact{
          organisation_id: row.organisation_id,
          workspace_id: row.workspace_id,
          adapter_id: row.adapter_id,
          change_request_id: row.id,
          work_item_id: row.work_item_id,
          kind: kind,
          key: "k#{System.unique_integer([:positive])}",
          state: :open,
          summary: "A line.",
          reported_at: ~U[2026-11-20 10:00:00.000000Z]
        },
        attrs
      )
    )
  end

  defp comment!(row, text, at, attrs \\ []) do
    fact!(
      row,
      "change.review_commented",
      [
        comment_author_name: "Riley Example",
        comment_text: text,
        comment_url: "https://code.example.com/example/shop/pull/8#c1",
        reported_at: at
      ] ++ attrs
    )
  end

  defp ids(scope, params \\ %{}), do: scope |> Page.list_open(params) |> page_ids()
  defp page_ids(page), do: Enum.map(page.rows, & &1.id)
  defp sorted(rows), do: rows |> Enum.map(& &1.public_id) |> Enum.sort()

  defp the_row(scope) do
    assert %{rows: [row], total: 1} = Page.list_open(scope, %{})
    row
  end

  describe "which change requests" do
    test "the open ones of the workspace's collections that have an address", ctx do
      work_item = work_item!(ctx)
      seen = seen!(ctx)
      run = run!(ctx, work_item)

      _accepted = seen!(ctx, state: :accepted, ended_at: ~U[2026-11-22 08:00:00.000000Z])
      _closed = seen!(ctx, state: :closed, ended_at: ~U[2026-11-22 08:00:00.000000Z])
      _no_address = run!(ctx, work_item, url: nil)
      _of_no_collection = seen!(ctx, collection: "R_other")

      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "R_elsewhere",
        workspace_id: workspace_fixture(ctx.scope.organisation).id
      })

      _of_elsewhere = seen!(ctx, collection: "R_elsewhere")

      assert %{total: 2, next: nil, prev: nil, first: 1} =
               page = Page.list_open(ctx.scope, %{})

      assert Enum.sort(page_ids(page)) == sorted([seen, run])
    end

    test "none to a person who may not read the workspace's work items", ctx do
      seen!(ctx)
      %{scope: outsider} = sign_up_fixture()
      scope = %{ctx.scope | user: outsider.user, membership: nil}
      none = %{rows: [], next: nil, prev: nil, first: 0, total: 0}

      assert Page.list_open(scope, %{}) == none
      assert Page.list_open(%{ctx.scope | workspace: nil}, %{}) == none
      assert Page.collections(scope) == []
    end
  end

  test "get_seen/2 is a seen one that the page lists", ctx do
    seen = seen!(ctx)
    run = run!(ctx, work_item!(ctx))
    closed = seen!(ctx, state: :closed, ended_at: ~U[2026-11-22 08:00:00.000000Z])
    elsewhere = seen!(ctx, collection: "R_other")

    assert Page.get_seen(ctx.scope, seen.public_id).id == seen.id

    for id <- [run.public_id, closed.public_id, elsewhere.public_id, seen.id, "x"] do
      refute Page.get_seen(ctx.scope, id)
    end

    %{scope: outsider} = sign_up_fixture()
    refute Page.get_seen(%{ctx.scope | user: outsider.user, membership: nil}, seen.public_id)
  end

  describe "get_take_in/2" do
    test "is the row of a seen one, with its text and its integration", ctx do
      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [title: "Forge"]
      )

      seen = seen!(ctx, body: "It shows the date.", body_format: "markdown", write_path: nil)
      assert %{row: row} = take_in = Page.get_take_in(ctx.scope, seen.public_id)
      assert row == the_row(ctx.scope)
      assert {row.id, row.unwritable, row.comment} == {seen.public_id, true, nil}

      assert Map.delete(take_in, :row) == %{
               body: "It shows the date.",
               body_format: "markdown",
               integration: "Forge"
             }

      assert %{body: nil, body_format: nil} = Page.get_take_in(ctx.scope, seen!(ctx).public_id)
    end

    test "has the newest comment that is open, linked or not", ctx do
      seen = seen!(ctx)
      comment!(seen, "Older.", ~U[2026-11-20 10:00:00.000000Z])
      comment!(seen, "Newest open.", ~U[2026-11-20 11:00:00.000000Z])
      comment!(seen, "Cleared.", ~U[2026-11-20 12:00:00.000000Z], state: :cleared)
      work_item = work_item!(ctx)
      link!(work_item, seen)

      assert %{row: row} = Page.get_take_in(ctx.scope, seen.public_id)
      assert row.comment.text == "Newest open."
      assert Enum.map(row.work_items, & &1.number) == [work_item.number]
    end

    test "is nil for any other, and to a person who may not read it", ctx do
      seen = seen!(ctx)
      run = run!(ctx, work_item!(ctx))
      closed = seen!(ctx, state: :closed, ended_at: ~U[2026-11-22 08:00:00.000000Z])
      no_collection = seen!(ctx, collection: "R_other")
      %{scope: outsider} = sign_up_fixture()

      # One of another workspace, and one of another organisation.
      source_collection_fixture(ctx.scope, ctx.connection, %{
        external_ref: "R_elsewhere",
        workspace_id: workspace_fixture(ctx.scope.organisation).id
      })

      there = seen!(ctx, collection: "R_elsewhere")
      connection = ticket_connection_fixture(outsider)
      source_collection_fixture(outsider, connection, %{external_ref: "R_shop"})
      theirs = seen!(%{ctx | scope: outsider, connection: connection})
      assert Page.get_take_in(outsider, theirs.public_id)

      for id <-
            Enum.map([run, closed, no_collection, there, theirs], & &1.public_id) ++
              [seen.id, "x", "cr_0000000000000000"] do
        refute Page.get_take_in(ctx.scope, id), id
      end

      refute Page.get_take_in(outsider, seen.public_id)

      refute Page.get_take_in(
               %{ctx.scope | user: outsider.user, membership: nil},
               seen.public_id
             )
    end
  end

  describe "the filters" do
    test "a collection, or several", ctx do
      shop = seen!(ctx)
      pay = seen!(ctx, collection: "R_pay")

      assert ids(ctx.scope, %{"collection" => ctx.shop.id}) == [shop.public_id]
      assert ids(ctx.scope, collection: [ctx.pay.id]) == [pay.public_id]

      assert Enum.sort(ids(ctx.scope, collection: [ctx.shop.id, ctx.pay.id])) ==
               sorted([shop, pay])
    end

    test "linked: by its run, or by a link that stands to a work item of the workspace", ctx do
      [one, undone, removed] = for _n <- 1..3, do: work_item!(ctx)

      there =
        work_item_fixture(%{ctx.scope | workspace: workspace_fixture(ctx.scope.organisation)})

      run = run!(ctx, work_item!(ctx))
      linked = seen!(ctx)
      link!(one, linked)

      alone = seen!(ctx)
      of_undone = seen!(ctx)
      link!(undone, of_undone)

      Repo.update_all(from(w in WorkItem, where: w.id == ^undone.id), set: [state: :undone])

      of_removed = seen!(ctx)
      link!(removed, of_removed, removed_at: DateTime.utc_now())
      of_there = seen!(ctx)
      link!(there, of_there)

      [taken_in, of_undone_source, source_there] = for _n <- 1..3, do: seen!(ctx)
      source_work_item_fixture(ctx.scope, taken_in)
      %{id: id} = source_work_item_fixture(ctx.scope, of_undone_source)
      Repo.update_all(from(w in WorkItem, where: w.id == ^id), set: [state: :undone])
      elsewhere = %{ctx.scope | workspace: Repo.get!(Workspace, there.workspace_id)}
      source_work_item_fixture(elsewhere, source_there)

      assert Enum.sort(ids(ctx.scope, linked: "yes")) == sorted([run, linked, taken_in])

      assert Enum.sort(ids(ctx.scope, linked: "no")) ==
               sorted([alone, of_undone, of_removed, of_there, of_undone_source, source_there])
    end

    test "each state, as the slots of a row show it", ctx do
      work_item = work_item!(ctx)
      artifact = artifact_fixture(work_item, "pull-request", "t-1")

      kinds = [
        [],
        ["change.conflicted"],
        ["change.checks_failed", "change.checks_running"],
        ["change.checks_running"],
        ["change.out_of_date", "change.conflicted"]
      ]

      seen =
        for kinds <- kinds, reported <- [false, true] do
          row = seen!(ctx, handed_over_reported: reported)
          Enum.each(kinds, &fact!(row, &1))
          row
        end

      # A cleared record is no state.
      cleared = seen!(ctx)
      fact!(cleared, "change.conflicted", state: :cleared)

      # A run's row is handed over where the newest entry written says so, whatever the
      # adapter reported.
      run =
        for {entries, n} <- Enum.with_index([[false, true], [true, false], []]) do
          row = run!(ctx, work_item, handed_over_reported: true)

          for {handed_over, i} <- Enum.with_index(entries) do
            version_fixture(artifact, n * 10 + i + 1,
              change_request_id: row.id,
              delivery_seq: n * 10 + i + 1,
              delivery_handed_over: handed_over
            )
          end

          row
        end

      rows = seen ++ [cleared] ++ run
      slots = ChangeRequests.slots(rows)

      has = fn row, state ->
        slots = slots[row.id]

        case state do
          :checks_failing -> slots.checks == :failing
          :checks_running -> slots.checks == :running
          :behind -> slots.behind
          state -> slots.state == state
        end
      end

      for state <- Page.states() do
        expected = Enum.filter(rows, &has.(&1, state))
        assert expected != [], inspect(state)

        assert Enum.sort(ids(ctx.scope, state: to_string(state))) == sorted(expected),
               inspect(state)
      end

      both = Enum.filter(rows, &(has.(&1, :behind) or has.(&1, :checks_running)))
      assert Enum.sort(ids(ctx.scope, state: [:behind, "checks_running"])) == sorted(both)
    end

    test "a collection of another workspace matches nothing", ctx do
      there =
        source_collection_fixture(ctx.scope, ctx.connection, %{
          external_ref: "R_elsewhere",
          workspace_id: workspace_fixture(ctx.scope.organisation).id
        })

      seen!(ctx)
      seen!(ctx, collection: "R_elsewhere")
      assert %{rows: [], total: 0} = Page.list_open(ctx.scope, collection: there.id)
    end

    test "together, every one of them holds", ctx do
      match = seen!(ctx, handed_over_reported: true)
      _other_state = seen!(ctx)
      _other_collection = seen!(ctx, collection: "R_pay", handed_over_reported: true)
      link!(work_item!(ctx), seen!(ctx, handed_over_reported: true))

      params = %{collection: ctx.shop.id, linked: "no", state: "handed_over"}
      assert %{total: 1} = page = Page.list_open(ctx.scope, params)
      assert page_ids(page) == [match.public_id]
    end

    test "a value that it does not know matches nothing, and an empty one is none", ctx do
      seen = seen!(ctx)

      for params <- [
            %{collection: "R_shop"},
            %{collection: Ecto.UUID.generate()},
            %{collection: List.duplicate(ctx.shop.id, 101)},
            %{collection: %{"a" => "b"}},
            %{linked: "maybe"},
            %{linked: ["yes", "no"]},
            %{state: "accepted"},
            %{state: ["open", ""]},
            %{state: <<0>>}
          ] do
        assert %{rows: [], total: 0} = Page.list_open(ctx.scope, params), inspect(params)
      end

      assert ids(ctx.scope, %{collection: [], linked: "", state: nil, after: ""}) ==
               [seen.public_id]
    end

    test "the workspace's collections, with how many open ones each has", ctx do
      for _n <- 1..2, do: seen!(ctx)
      run!(ctx, work_item!(ctx), url: nil, collection: "R_pay")

      collections = Page.collections(ctx.scope)

      assert Enum.filter(collections, &(&1.key in [ctx.pay.id, ctx.shop.id])) == [
               %{key: ctx.pay.id, label: "Payments", count: 0},
               %{key: ctx.shop.id, label: "Shop", count: 2}
             ]
    end
  end

  describe "the order and the pager" do
    test "the one opened last first, by its system's time, else by ours", ctx do
      at = fn hour -> DateTime.new!(~D[2026-11-20], Time.new!(hour, 0, 0)) end
      ours = fn hour -> DateTime.new!(~D[2026-11-20], Time.new!(hour, 0, 0, {0, 6})) end

      third = seen!(ctx, created_at: at.(8), opened_at: ours.(12), seen_at: at.(20))
      first = seen!(ctx, created_at: at.(10), opened_at: ours.(1), seen_at: at.(1))
      second = seen!(ctx, opened_at: ours.(9))
      run = run!(ctx, work_item!(ctx), opened_at: ours.(7))

      version_fixture(artifact_fixture(work_item!(ctx), "pull-request", "t-1"), 1,
        change_request_id: run.id,
        delivery: :sent,
        delivery_at: ours.(23)
      )

      assert ids(ctx.scope) == Enum.map([first, second, third, run], & &1.public_id)
    end

    test "pages both ways, with rows of the same time", ctx do
      size = Page.page_size()

      for n <- 1..(2 * size + 1) do
        seen!(ctx, created_at: DateTime.add(~U[2026-11-20 08:00:00Z], div(n, 3), :second))
      end

      first = Page.list_open(ctx.scope, %{})
      second = Page.list_open(ctx.scope, %{after: first.next})
      third = Page.list_open(ctx.scope, %{after: second.next})

      assert {first.first, first.prev} == {1, nil}
      assert second.first == size + 1
      assert {third.first, third.next} == {2 * size + 1, nil}
      assert for(page <- [first, second, third], do: page.total) |> Enum.uniq() == [2 * size + 1]
      all = Enum.flat_map([first, second, third], &page_ids/1)
      assert length(Enum.uniq(all)) == 2 * size + 1

      assert Page.list_open(ctx.scope, %{before: third.prev}) == second
      assert Page.list_open(ctx.scope, %{before: second.prev}) == first

      # Behind the last row of all, as once the rows of a last page are gone.
      assert Page.list_open(ctx.scope, after: cursor(List.last(third.rows))) == first
    end

    defp cursor(row) do
      change_request = Repo.get_by!(ChangeRequest, public_id: row.id)
      "#{DateTime.to_unix(change_request.created_at, :microsecond)}.#{row.id}"
    end

    test "a cursor that is none matches nothing", ctx do
      id = seen!(ctx).public_id

      for cursor <- [
            "x",
            id,
            "1.#{id}.1",
            "-99999999999999999.#{id}",
            "99999999999999999999.#{id}",
            "1.cr_x",
            :invalid,
            String.duplicate("1", 65)
          ],
          key <- [:after, :before] do
        assert %{rows: [], next: nil, prev: nil, first: 0} =
                 Page.list_open(ctx.scope, %{key => cursor})
      end

      assert %{rows: []} = Page.list_open(ctx.scope, after: "1.#{id}", before: "1.#{id}")
    end
  end

  describe "a row" do
    test "a seen one: its words, its collection, and whether a run can write to it", ctx do
      Repo.update_all(from(n in Node, where: n.id == ^ctx.connection.adapter_id),
        set: [
          change_kinds: ["pull-request"],
          change_nouns: %{
            "pull-request" => %{"one" => "pull request", "other" => "pull requests"}
          }
        ]
      )

      seen = seen!(ctx, write_path: nil, external_ref: "#12")

      row = the_row(ctx.scope)
      assert row.origin == :seen
      assert row.title == "Keep the sale price in the basket"
      assert row.line.ref == "#12"
      assert row.line.url == seen.url
      assert %{state: :open, checks: nil, behind: false} = row.line
      assert row.noun == %{one: "pull request", other: "pull requests"}
      assert row.collection == "Shop"
      assert {row.work_items, row.opened, row.unwritable} == {[], nil, true}
    end

    test "a run's: its work item and when it opened, with or without a title", ctx do
      work_item = work_item!(ctx)
      run = run!(ctx, work_item, path: "example/shop")

      row = the_row(ctx.scope)
      assert {row.origin, row.title, row.unwritable} == {:run, nil, false}
      assert row.collection == "example/shop"
      assert row.opened == %{by: nil, at: run.opened_at}
      assert row.work_items == [%{number: work_item.number, title: work_item.title}]
    end

    test "a run's of another workspace that has the collection too, with no work item", ctx do
      there = %{ctx.scope | workspace: workspace_fixture(ctx.scope.organisation)}
      work_item = work_item!(%{ctx | scope: there})
      run = run!(ctx, work_item)

      row = the_row(ctx.scope)
      assert {row.id, row.origin, row.work_items} == {run.public_id, :run, []}
      assert row.title == nil
      assert ids(ctx.scope, linked: "yes") == [run.public_id]
    end

    test "linked to two work items, and not to one whose link was removed", ctx do
      [one, two, three] = for _n <- 1..3, do: work_item!(ctx)
      seen = seen!(ctx)
      link!(one, seen)
      link!(two, seen)
      link!(three, seen, removed_at: DateTime.utc_now())

      assert Enum.map(the_row(ctx.scope).work_items, & &1.number) == [one.number, two.number]
    end

    test "one that a work item was taken in from: the work item, and no comment", ctx do
      row = seen!(ctx)
      comment!(row, "Why here?", ~U[2026-11-20 10:00:00.000000Z])
      work_item = source_work_item_fixture(ctx.scope, row)

      assert %{comment: nil, work_items: [%{number: number}]} = the_row(ctx.scope)
      assert number == work_item.number
    end

    test "who opened a seen one and when, only where its adapter reported both", ctx do
      at = ~U[2026-11-20 08:00:00Z]
      seen = seen!(ctx, author_name: "Riley Example", created_at: at)
      assert the_row(ctx.scope).opened == %{by: "Riley Example", at: at}

      for change <- [[author_name: nil], [author_name: "Riley Example", created_at: nil]] do
        Repo.update_all(from(c in ChangeRequest, where: c.id == ^seen.id), set: change)
        assert the_row(ctx.scope).opened == nil
      end
    end

    test "the newest comment that is open, until a work item links the row", ctx do
      seen = seen!(ctx)
      comment!(seen, "Older.", ~U[2026-11-20 10:00:00.000000Z])
      comment!(seen, "Newest open.", ~U[2026-11-20 11:00:00.000000Z])
      comment!(seen, "Cleared.", ~U[2026-11-20 12:00:00.000000Z], state: :cleared)

      assert the_row(ctx.scope).comment == %{
               name: "Riley Example",
               text: "Newest open.",
               at: ~U[2026-11-20 11:00:00.000000Z]
             }

      link!(work_item!(ctx), seen)
      assert the_row(ctx.scope).comment == nil
    end

    test "no comment on a run's", ctx do
      run = run!(ctx, work_item!(ctx))
      comment!(run, "Please add a test.", ~U[2026-11-20 10:00:00.000000Z])
      assert the_row(ctx.scope).comment == nil
    end
  end
end

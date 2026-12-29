defmodule ApiaryProWeb.RunCancelReaderTest do
  # Cancel run shows only to a person who may cancel the run (`run.cancel`): a person of
  # the operator of a workspace, who reads the workspace and changes nothing there, has no
  # Cancel run on the page of a running run, or of a lost run that may still attach again
  # (`ApiaryWeb.RunLive.Show`), and no Cancel Explore on its work item
  # (`ApiaryWeb.WorkItemLive.Show`). The organisation's owner has both.
  # Not async: the features are the node's.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.MemberRunsFixtures
  import Apiary.NodesFixtures

  alias Apiary.{Access, Repo}
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem
  alias ApiaryPro.OperatorsFixtures

  @moduletag with_features: Apiary.Features.all()

  setup do
    operator = OperatorsFixtures.operator_fixture(%{organisation_name: "Hive Ops"})
    operated = OperatorsFixtures.operated_fixture(operator.scope, "Acme")
    owner = operated.owner.scope

    pool = pool_fixture(owner)
    %{access_key: key} = enrolled_key_fixture(owner, pool)
    %{dispatch_run: dispatch_run, run: run} = handed_over_fixture(owner, key)
    run = Repo.get!(Run, run.id)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
    place = "/#{operated.organisation.slug}/#{operated.workspace.slug}"

    %{
      people: %{reader: operator.user, owner: operated.owner.user},
      reader_scope: operated.scope,
      run: run,
      owner_scope: owner,
      place: place,
      run_page: "#{place}/runs/#{run.number}",
      work_item_page: "#{place}/work/#{work_item.number}/explore"
    }
  end

  defp open(conn, user, path) do
    {:ok, lv, _html} = live(log_in_user(conn, user), path)
    lv
  end

  test "the operator's person may not cancel a run in the operated workspace", ctx do
    refute Access.can?(ctx.reader_scope, :"run.cancel", ctx.run)
  end

  test "the run page has Cancel run for the owner and none for the reader", ctx do
    assert has_element?(open(ctx.conn, ctx.people.owner, ctx.run_page), "#run-cancel")
    refute has_element?(open(ctx.conn, ctx.people.reader, ctx.run_page), "#run-cancel")
  end

  test "a lost run that may still attach has Cancel run for the owner, none for the reader",
       ctx do
    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
        set: [
          state: "lost",
          lost_at: DateTime.utc_now(),
          silenced_at: nil,
          backstop_at: DateTime.add(DateTime.utc_now(), 3600, :second)
        ]
      )

    assert has_element?(open(ctx.conn, ctx.people.owner, ctx.run_page), "#run-cancel")
    refute has_element?(open(ctx.conn, ctx.people.reader, ctx.run_page), "#run-cancel")

    button = "#work-item-explore-run-cancel"
    assert has_element?(open(ctx.conn, ctx.people.owner, ctx.work_item_page), button)
    refute has_element?(open(ctx.conn, ctx.people.reader, ctx.work_item_page), button)
  end

  test "the work item has Cancel Explore for the owner and none for the reader", ctx do
    button = "#work-item-explore-run-cancel"
    assert has_element?(open(ctx.conn, ctx.people.owner, ctx.work_item_page), button)
    refute has_element?(open(ctx.conn, ctx.people.reader, ctx.work_item_page), button)
  end

  test "a person who only reads sees who has a work item, and may not free it", ctx do
    %{work_item: work_item, run: run} = member_run_fixture(ctx.owner_scope)

    for {path, button} <- [
          {"#{ctx.place}/work/#{work_item.number}", "#work-item-leave"},
          {"#{ctx.place}/runs/#{run.number}", "#run-leave"}
        ] do
      assert has_element?(open(ctx.conn, ctx.people.owner, path), button, "Hand back")

      view = open(ctx.conn, ctx.people.reader, path)
      assert render(view) =~ "With #{Apiary.Accounts.User.short_name(ctx.people.owner.email)}"
      refute has_element?(view, button)
      render_click(view, "ask_leave")
      refute has_element?(view, "#leave-dialog")
    end
  end
end

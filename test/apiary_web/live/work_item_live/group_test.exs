defmodule ApiaryWeb.WorkItemLive.GroupTest do
  # A group on a work item's Details (`ApiaryWeb.WorkItemLive.Show`): Add work item, its
  # page (`ApiaryWeb.WorkItemLive.AddWorkItem`), the group's work items, and the group a
  # grouped work item is in.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Apiary.WorkItemsFixtures, only: [work_item_fixture: 2]

  alias Apiary.{Edition, EditionStubs, Repo}
  alias Apiary.WorkItems.Group

  @moduletag needs: :factory

  setup :register_and_log_in_user

  setup %{scope: scope} do
    group = work_item_fixture(scope, title: "Spring release", external_ref: "acme/shop#7")
    member = work_item_fixture(scope, title: "Sort past orders", external_ref: "acme/shop#3")
    %{group: group, member: member}
  end

  defp item_path(scope, number), do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

  test "Add work item links a work item, which the group's Details list", ctx do
    %{conn: conn, scope: scope, group: group, member: member} = ctx
    {:ok, view, _html} = live(conn, item_path(scope, group.number))

    assert view
           |> element("#work-item-details-add-member")
           |> render() =~ "Add work item"

    {:ok, page, html} = live(conn, item_path(scope, group.number) <> "/add-work-item")
    assert html =~ "Sort past orders"
    refute has_element?(page, "#add-work-item-#{group.number}")

    page |> element("#add-work-item-#{member.number}") |> render_click()
    assert_redirect(page, item_path(scope, group.number))

    {:ok, view, _html} = live(conn, item_path(scope, group.number))
    members = view |> element("#work-item-details-members") |> render()
    assert members =~ "Work items"
    assert members =~ "Sort past orders"
    assert members =~ ~s(href="#{item_path(scope, member.number)}")

    {:ok, view, _html} = live(conn, item_path(scope, member.number))
    assert view |> element("#work-item-details-group") |> render() =~ "Spring release"
    refute has_element?(view, "#work-item-details-add-member")

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, item_path(scope, member.number) <> "/add-work-item")

    assert to == item_path(scope, member.number)
  end

  test "a person who may not link work items gets no button, no page and no link", ctx do
    %{conn: conn, scope: scope, group: group, member: member} = ctx
    {:ok, page, _html} = live(conn, item_path(scope, group.number) <> "/add-work-item")
    :ok = Edition.put_test_stub(EditionStubs.NoLinkChange)

    page |> element("#add-work-item-#{member.number}") |> render_click()
    refute Repo.exists?(Group)

    {:ok, view, _html} = live(conn, item_path(scope, group.number))
    refute has_element?(view, "#work-item-details-add-member")

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, item_path(scope, group.number) <> "/add-work-item")

    assert to == item_path(scope, group.number)
  end

  test "a group is not offered on another work item's page", ctx do
    %{conn: conn, scope: scope, group: group, member: member} = ctx
    other = work_item_fixture(scope, title: "Summer release", external_ref: "acme/shop#9")
    {:ok, _link} = Group.add(scope, group, member.number)

    {:ok, page, _html} = live(conn, item_path(scope, other.number) <> "/add-work-item")
    refute has_element?(page, "#add-work-item-#{group.number}")
    refute has_element?(page, "#add-work-item-#{member.number}")
  end
end

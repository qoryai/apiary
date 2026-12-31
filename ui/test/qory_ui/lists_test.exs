defmodule QoryUI.ListsTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QoryUI.Lists

  alias Phoenix.LiveView.JS

  @rows [%{id: "a", name: "Ada", posts: 3}, %{id: "b", name: "Bo", posts: 12}]

  test "a table has a heading for each column, a row for each item and its actions" do
    assigns = %{rows: @rows}

    html =
      rendered_to_string(~H"""
      <.table id="people" label="People" rows={@rows} row_id={& &1.id}>
        <:header col="pick"><input type="checkbox" aria-label="All" /></:header>
        <:col :let={row} key="pick"><input type="checkbox" aria-label={row.name} /></:col>
        <:col :let={row} label="Name" kind="title">{row.name}</:col>
        <:col :let={row} label="Posts" kind="num" from="sm">{row.posts}</:col>
        <:action :let={row}>Edit {row.name}</:action>
      </.table>
      """)

    assert html =~ ~r/role="region" aria-label="People"/
    assert html =~ ~s(aria-label="All")
    assert html =~ ~r/<th scope="col" class="q-num q-from-sm ?">/
    assert html =~ ~r/<tr id="b".*Bo.*12.*Edit Bo/s
    refute html =~ "q-confirm-cell"
  end

  test "a row that asks to confirm shows the question in place of its cells" do
    assigns = %{rows: @rows}

    html =
      rendered_to_string(~H"""
      <.table id="people" label="People" rows={@rows} row_id={& &1.id} confirming="b">
        <:col :let={row} label="Name">{row.name}</:col>
        <:action>Edit</:action>
        <:confirm :let={row}>
          <.inline_confirm id="b-confirm" question={["Remove ", {:b, row.name}, "?"]} cancel="/people">
            They lose access.
            <:action><button>Yes, remove</button></:action>
          </.inline_confirm>
        </:confirm>
      </.table>
      """)

    assert html =~ ~s(colspan="2" class="q-confirm-cell")
    assert html =~ "Remove <b>Bo</b>?"
    assert html =~ ~s(aria-describedby="b-confirm-sub")
    assert html =~ "Cancel"
    assert length(Regex.scan(~r/Edit/, html)) == 1
  end

  test "a row's menu has its items, and shows no button without one" do
    assigns = %{none: false}

    html =
      rendered_to_string(~H"""
      <.row_menu id="ada-menu" label="Actions for Ada">
        <.menu_heading title="Ada" sub="Owner" />
        <.menu_item patch="/ada">Open</.menu_item>
        <.menu_divider />
        <.menu_item checked={true} hint="Everyone" phx-click="all">All</.menu_item>
        <.menu_item checked={false} multiple type="submit" name="a" value="1">Some</.menu_item>
      </.row_menu>
      """)

    assert html =~ ~s(phx-hook="Menu")
    assert html =~ ~s(aria-label="Actions for Ada")
    assert html =~ ~r/<a href="\/ada"[^>]*role="menuitem"/
    assert html =~ ~r/role="menuitemradio" tabindex="-1" aria-checked="true"/
    assert html =~ ~r/type="submit" role="menuitemcheckbox"/

    empty =
      rendered_to_string(~H"""
      <.row_menu id="m" label="Actions">
        <.menu_item :if={@none}>Open</.menu_item>
      </.row_menu>
      """)

    refute empty =~ "<button"
  end

  test "views, search, sort and tokens make a list's bar" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.views label="Views">
        <:view patch="/people" count={2} current>All</:view>
        <:view patch="/people?off">Suspended</:view>
      </.views>
      <.list_search id="find" label="Find a person" value="ad" />
      <.sort_menu id="sort" current="Newest first" label="Newest">
        <.menu_item checked patch="/people?by=name">Newest first</.menu_item>
      </.sort_menu>
      <.filter_tokens id="on" clear="/people">
        <:token patch="/people" label="Remove owner">owner</:token>
        <:token patch={nil} label="">fixed</:token>
      </.filter_tokens>
      """)

    assert html =~ ~r/aria-current="page"[^>]*>\s*All<span class="q-views-n">2</
    assert html =~ ~r/id="find"[^>]*phx-change="search" phx-submit="search"/
    assert html =~ ~s(phx-debounce="200")
    assert html =~ ~s(aria-label="Sort: Newest first")
    assert length(Regex.scan(~r/class="q-tok-x"/, html)) == 1
    assert html =~ ~r/id="on-clear"[^>]*>\s*Clear/

    on_enter = rendered_to_string(~H|<.list_search id="find" label="Find" live={false} />|)
    refute on_enter =~ "phx-change"
    refute on_enter =~ "phx-debounce"
  end

  test "a filter menu lists its values, or the sections that hold them" do
    assigns = %{}

    values =
      rendered_to_string(~H"""
      <.filter_menu id="filter" count={2}>
        <.menu_item checked multiple>Owner</.menu_item>
      </.filter_menu>
      """)

    assert values =~ ~s(role="menu" aria-label="Filter")
    assert values =~ ~s(<span class="q-listmenu-n">2</span>)

    sections =
      rendered_to_string(~H"""
      <.filter_menu id="filter" label="Narrow">
        <:section key="role" label="Role" icon="hero-users" value="Owner">Roles</:section>
      </.filter_menu>
      """)

    assert sections =~ ~s(role="group" aria-label="Narrow")
    assert sections =~ ~r/id="filter-open-role"[^>]*aria-describedby="filter-value-role"/
    assert sections =~ ~s(<div id="filter-body-role">Roles</div>)
    assert sections =~ "Back to every filter"
  end

  test "a state needs someone only when it is hot" do
    assigns = %{}

    refute rendered_to_string(~H|<.state_word>Rotated</.state_word>|) =~ "q-stw-dot"
    hot = rendered_to_string(~H|<.state_word hot tone="error">Failed</.state_word>|)
    assert hot =~ "q-stw-error"
    assert hot =~ "q-stw-dot"
  end

  test "Cancel runs a command too" do
    assigns = %{cancel: JS.push("keep")}

    html =
      rendered_to_string(~H"""
      <.inline_confirm id="c" question="Stop?" cancel={@cancel} cancel_label="Keep it">
        <:action>Stop</:action>
      </.inline_confirm>
      """)

    assert html =~ "Keep it"
    assert html =~ "keep"
    refute html =~ "c-sub"
  end
end

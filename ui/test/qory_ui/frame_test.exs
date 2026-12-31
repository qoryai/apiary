defmodule QoryUI.FrameTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QoryUI.Frame

  @acme %{key: "acme", name: "Acme", href: "/acme", current: true}
  @example %{key: "example", name: "Example", href: "/example?from=switch&tab=2"}

  @workspace_words %{
    show: "Show the workspaces of %{name}",
    children: "Workspaces of %{name}",
    back: "Organisations",
    empty: "No workspace yet"
  }

  defp switcher_html(assigns) do
    assigns = Map.merge(%{id: "organisation-menu", links: [], words: %{}}, assigns)
    rendered_to_string(~H"<.switcher id={@id} items={@items} links={@links} words={@words} />")
  end

  defp bar_html(crumbs, page_base \\ nil) do
    assigns = %{crumbs: crumbs, page_base: page_base}

    rendered_to_string(~H"""
    <.top_bar crumbs={@crumbs} page_base={@page_base}>
      <:start>START</:start>
      <:menu>MENU</:menu>
      <:actions>ACTIONS</:actions>
      <:account>ACCOUNT</:account>
    </.top_bar>
    """)
  end

  defp count(html, part), do: length(String.split(html, part)) - 1

  # The classes of each segment, in order.
  defp segments(html),
    do: for([_, class] <- Regex.scan(~r/<li class="([^"]*)"/, html), do: String.trim(class))

  describe "switcher/1" do
    test "items without children have one panel, in the words of organisations" do
      html = switcher_html(%{items: [@acme, @example]})

      assert html =~ ~s(class="q-switcher q-switcher-one")
      assert html =~ ~s(aria-label="Switch organisation")
      assert html =~ ~s(placeholder="Find an organisation…")
      assert html =~ ~s(data-other="%{count} organisations match.")
      assert html =~ ~r/id="organisation-menu-heading"[^>]*>\s*Your organisations/
      assert html =~ ~r/id="organisation-menu-switch-acme"[^>]*aria-current="true"/
      refute html =~ ~r/id="organisation-menu-switch-example"[^>]*aria-current/
      refute html =~ "data-back"
      refute html =~ "data-show"
      refute html =~ "q-switcher-foot"
    end

    test "a link is as the application gave it, query included" do
      assert switcher_html(%{items: [@acme, @example]}) =~
               ~s(href="/example?from=switch&amp;tab=2")
    end

    test "items with children have two panels, the current item's children shown" do
      production = %{id: "acme_production", name: "Production", href: "/acme/production"}
      items = [Map.put(@acme, :children, [production]), Map.put(@example, :children, [])]
      html = switcher_html(%{items: items, words: @workspace_words})

      assert html =~ ~s(class="q-switcher q-switcher-two")
      assert html =~ ~s(aria-label="Show the workspaces of Acme")
      assert html =~ ~r/id="organisation-menu-heading-example"[^>]*>\s*Workspaces of Example/
      assert html =~ ~s(id="acme_production")
      assert count(html, "No workspace yet") == 1
      refute html =~ ~r/id="organisation-menu-of-acme" data-workspaces="acme" hidden/
      assert html =~ ~r/id="organisation-menu-of-example" data-workspaces="example" hidden/
    end

    test "an item is found by its words, or by its name" do
      html = switcher_html(%{items: [Map.put(@acme, :words, ["Acme", nil, "ACME-1"]), @example]})

      assert html =~ ~s(data-search="acme acme-1")
      assert html =~ ~s(data-search="example")
    end

    test "with one place, or none, the links at the foot are the menu's use" do
      links = [%{key: :new, label: "New organisation", icon: "hero-plus-micro", navigate: "/new"}]

      for {items, places} <- [{[@acme], 1}, {[], 0}] do
        html = switcher_html(%{items: items, links: links})
        assert count(html, "data-switch") == places
        assert html =~ ~r/<a href="\/new"[^>]*id="organisation-menu-new"/
      end
    end

    test "many places are all in the markup, each once" do
      items = for i <- 1..60, do: %{key: "org-#{i}", name: "Organisation #{i}", href: "/org-#{i}"}
      html = switcher_html(%{items: items})

      assert count(html, "data-switch") == 60
      assert count(html, ~s(id="organisation-menu-switch-org-6")) == 1
    end
  end

  describe "top_bar/1" do
    test "without another place to go to, the organisation has no chevron and no hook" do
      html = bar_html([%{label: "Acme", avatar: true, navigate: "/acme"}, %{label: "Members"}])

      assert html =~ ~s(id="organisation-block")
      refute html =~ "phx-hook"
      refute html =~ "data-switcher-open"
      assert html =~ ~r/aria-current="page"[^>]*>\s*<span class="truncate">\s*Members/
    end

    test "a segment's chevron opens its menu, named by the segment" do
      acme = %{label: "Acme", avatar: true, navigate: "/acme", menu: "organisation-menu"}
      html = bar_html([acme])

      assert html =~ ~r/id="breadcrumb-menus"[^>]*phx-hook="Switcher"/
      assert html =~ ~s(id="organisation-menu-button")
      assert html =~ ~s(aria-controls="organisation-menu")
      assert html =~ ~s(aria-label="Switch organisation, current: Acme")
      refute html =~ "data-page-base"
      assert bar_html([acme], "/acme/production") =~ ~s(data-page-base="/acme/production")
    end

    test "a phone keeps the last segment, and those that say so" do
      acme = %{label: "Acme", avatar: true, navigate: "/acme"}
      members = %{label: "Members", navigate: "/acme/members", phone: :back}
      dana = %{label: "Dana"}

      assert segments(bar_html([acme, members, dana])) ==
               [
                 "q-trail-item q-trail-lead",
                 "q-trail-item q-trail-lead q-trail-up",
                 "q-trail-item"
               ]

      kept = bar_html([Map.put(acme, :phone, :keep), dana])
      assert segments(kept) == ["q-trail-item q-trail-tile", "q-trail-item"]
      refute kept =~ "max-md:hidden"
      assert kept =~ ~s(aria-hidden="true">/</span>)

      # The way back is the segment just before the last, and a link.
      assert segments(bar_html([members, acme, dana])) ==
               ["q-trail-item q-trail-lead", "q-trail-item q-trail-lead", "q-trail-item"]
    end

    test "its slots stand in order, and it has no breadcrumb without segments" do
      assert bar_html([%{label: "Acme", avatar: true}]) =~
               ~r/START.*id="breadcrumb".*MENU.*ACTIONS.*ACCOUNT/s

      html = bar_html(nil)
      refute html =~ "breadcrumb"
      assert html =~ ~r/START.*ACTIONS.*ACCOUNT/s
    end
  end

  # A link of the side menu, from its id to its end.
  defp entry(html, key),
    do: ~r/<a[^>]*id="nav-#{key}".*?<\/a>/s |> Regex.run(html) |> hd()

  defp menu_html(groups, foot \\ [], shortcut \\ nil) do
    assigns = %{groups: groups, foot: foot, shortcut: shortcut}

    rendered_to_string(~H"""
    <.side_menu label="Example" groups={@groups} foot={@foot} shortcut={@shortcut}>
      <:head>HEAD</:head>
      <:above>ABOVE</:above>
      <:below>BELOW</:below>
      <:brand>BRAND</:brand>
      <:under>UNDER</:under>
    </.side_menu>
    """)
  end

  @home %{key: "home", label: "Home", icon: "hero-home", navigate: "/acme"}
  @people %{
    key: "people",
    label: "People",
    icon: "hero-users",
    navigate: "/acme/members",
    pages: [
      %{key: "members", label: "Members", navigate: "/acme/members", current: true},
      %{key: "invitations", label: "Invitations", navigate: "/acme/invitations"}
    ]
  }

  describe "side_menu/1" do
    test "a group is named by its label, its heading, or its first entry" do
      html =
        menu_html([
          %{key: :a, items: [@home]},
          %{key: :b, items: [@home], heading: "Work"},
          %{key: :c, items: [@home], heading: "Work", label: "Main"}
        ])

      assert html =~ ~r/aria-label="Home" id="nav-group-a"/
      assert html =~ ~r/aria-label="Work" id="nav-group-b"/
      assert html =~ ~r/aria-label="Main" id="nav-group-c"/
      assert count(html, "q-nav-heading") == 2
    end

    test "its slots stand in order around the groups and the foot" do
      settings = %{key: "settings", label: "Settings", icon: "hero-cog", navigate: "/settings"}
      html = menu_html([%{key: "main", items: [@home]}], [settings])

      assert html =~
               ~r/HEAD.*Close menu.*ABOVE.*nav-home.*BELOW.*nav-settings.*BRAND.*sidebar-collapse.*UNDER/s
    end

    test "an entry is the page itself, or the parent of it" do
      current = fn value ->
        [%{key: "main", items: [Map.put(@home, :current, value)]}] |> menu_html() |> entry("home")
      end

      refute current.(false) =~ "aria-current"
      assert current.(true) =~ ~s(aria-current="page")
      refute current.(true) =~ "q-nav-parent"
      assert current.(:parent) =~ ~s(aria-current="true")
      assert current.(:parent) =~ "q-nav-parent"
    end

    test "the pages of an entry show only while the page is under it" do
      under = menu_html([%{key: "main", items: [@home, Map.put(@people, :current, :parent)]}])

      assert entry(under, "people") =~ "q-nav-area"
      assert entry(under, "people-members") =~ ~s(aria-current="page")
      assert entry(under, "people-members") =~ ~s(href="/acme/members")
      refute entry(under, "people-invitations") =~ "aria-current"

      for current <- [nil, true] do
        html = menu_html([%{key: "main", items: [Map.put(@people, :current, current)]}])
        refute html =~ "q-nav-area"
        refute html =~ "nav-people-members"
      end
    end

    test "a page can be the parent of the page itself, and can have any key" do
      page = %{key: "pages", label: "Pages", navigate: "/acme/pages", current: :parent}
      people = Map.merge(@people, %{current: :parent, pages: [page]})
      html = menu_html([%{key: "main", items: [people]}])

      assert entry(html, "people-pages") =~ ~s(aria-current="true")
      assert count(html, ~s(id="nav-people-pages")) == 1
    end

    test "a group without items is not drawn" do
      html =
        menu_html([
          %{key: :a, items: []},
          %{key: :b, items: [], heading: "Work"},
          %{key: :c, items: [@home]}
        ])

      assert count(html, "<nav") == 1
      refute html =~ "Work"
    end

    test "an external entry has an arrow, and opens in the same tab" do
      site = %{key: "site", label: "Site", icon: "hero-globe-alt", href: "/site", external: true}
      html = menu_html([%{key: "main", items: [@home]}], [site])

      assert entry(html, "site") =~ ~s(href="/site")
      refute entry(html, "site") =~ "target"
      assert entry(html, "site") =~ "hero-arrow-top-right-on-square-micro"
      refute entry(html, "home") =~ "hero-arrow"
    end

    test "an entry's longer name and its end" do
      at_end = %{text: "3", title: "3 alive", dot: true, id: "alive"}
      runs = Map.merge(@home, %{title: "Runs of example", end: at_end})
      html = [%{key: "main", items: [runs]}] |> menu_html() |> entry("home")

      assert html =~ ~s(aria-label="Runs of example")
      assert html =~ ~s(data-title="Runs of example")
      assert html =~ ~r/id="alive" class="q-nav-count[^"]*" title="3 alive"/
      assert html =~ "q-dot"

      plain = [%{key: "main", items: [%{@home | label: "Runs"} |> Map.put(:end, %{text: "3"})]}]
      refute plain |> menu_html() |> entry("home") =~ "q-dot"
    end

    test "a key makes it narrow only where the application gives one" do
      groups = [%{key: "main", items: [@home]}]

      refute menu_html(groups) =~ "aria-keyshortcuts"
      assert menu_html(groups, [], "[") =~ ~s(aria-keyshortcuts="[")
    end
  end

  describe "shell/1" do
    defp shell_html(assigns) do
      rendered_to_string(~H"""
      <.shell width="read">
        <:bar>BAR</:bar>
        <:side :if={@side}>SIDE</:side>
        <:column :if={@column}>COLUMN</:column>
        PAGE
        <:overlay>OVERLAY</:overlay>
      </.shell>
      """)
    end

    test "the bar, the side menu in its drawer, the second column and the page, in order" do
      html = shell_html(%{side: true, column: true})

      assert html =~
               ~r/skip-to-content.*phx-hook="NavDrawer".*BAR.*id="nav-drawer".*SIDE.*COLUMN.*q-page-read.*PAGE.*OVERLAY/s

      assert html =~ "q-has-second"
      refute shell_html(%{side: true, column: false}) =~ "q-has-second"
    end

    test "without a side menu the page stands under the bar, with no drawer" do
      html = shell_html(%{side: false, column: false})

      assert html =~ ~r/BAR.*id="shell-content".*PAGE.*OVERLAY/s
      assert count(html, "PAGE") == 1
      refute html =~ "nav-drawer"
    end
  end

  test "the bar opens the drawer only where the page has a side menu" do
    refute bar_html([%{label: "Members"}]) =~ "nav-drawer-open"

    assigns = %{}
    html = rendered_to_string(~H"<.top_bar drawer crumbs={[]}>
  <:start>START</:start>
</.top_bar>")
    assert html =~ ~r/id="nav-drawer-open".*aria-label="Open menu".*START/s
  end

  test "the line under the account's address is the package's, the application's, or none" do
    assigns = %{}

    assert rendered_to_string(~H|<.account_menu email="a@example.com" log_out="/out" />|) =~
             "Your personal account"

    assert rendered_to_string(
             ~H|<.account_menu email="a@example.com" note="Editor" log_out="/out" />|
           ) =~ "Editor"

    refute rendered_to_string(
             ~H|<.account_menu email="a@example.com" note={nil} log_out="/out" />|
           ) =~ "user-menu-account"
  end

  test "a product without a menu is its mark and its name" do
    assigns = %{}
    html = rendered_to_string(~H|<.brand_menu name="Example" direction="up" />|)

    assert html =~ "Example"
    refute html =~ "<button"
    refute html =~ "q-brand-chev"
  end

  test "the account menu has the links it is given around the theme, then Log out" do
    assigns = %{
      links: [%{key: :settings, label: "Settings", icon: "hero-user-circle", href: "/settings"}],
      more: [%{key: :admin, label: "Admin", icon: "hero-server-stack", href: "/admin"}]
    }

    html =
      rendered_to_string(~H"""
      <.account_menu email="dana@example.com" links={@links} more_links={@more} log_out="/log-out" />
      """)

    assert html =~ "Your personal account"
    assert html =~ ~s(aria-label="Account menu, dana@example.com")

    assert html =~
             ~r/user-menu-settings.*theme-menu-system.*user-menu-admin.*data-method="delete".*user-menu-log-out/s
  end

  test "the product's menu has the application's entries: a link, a rule, plain content" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.brand_menu name="Example" direction="up">
        <:item id="docs" href="/docs" icon="hero-book-open">Docs</:item>
        <:item separator />
        <:item id="source" href="https://example.com" external>Source</:item>
        <:item id="note" class="q-note">Note</:item>
      </.brand_menu>
      """)

    assert html =~ ~s(aria-label="Example menu")
    assert html =~ "dropdown-top"

    assert html =~
             ~r/id="docs".*role="separator".*id="source".*<li[^>]* class="q-note"/s

    assert count(html, ~s(target="_blank")) == 1
  end
end

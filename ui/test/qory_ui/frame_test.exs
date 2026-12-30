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

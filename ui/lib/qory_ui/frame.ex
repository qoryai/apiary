defmodule QoryUI.Frame do
  @moduledoc """
  The frame of a signed-in page: the top bar with the breadcrumb, the switchers that open
  from it, the account menu, the side menu and the product's menu.

  The application gives data: which places and pages the reader may see, their order, their
  names and their links. The package draws them, and knows no scope, route or right. A menu
  shows where the application gives one.

      <QoryUI.Frame.shell width="list">
        <:bar>
          <QoryUI.Frame.top_bar drawer crumbs={[
            %{label: "Acme", avatar: true, navigate: "/acme", menu: "organisation-menu", phone: :keep},
            %{label: "Members"}
          ]}>
            <:menu>
              <QoryUI.Frame.switcher
                id="organisation-menu"
                items={[
                  %{key: "acme", name: "Acme", href: "/acme", current: true},
                  %{key: "example", name: "Example", href: "/example"}
                ]}
              />
            </:menu>
            <:account>
              <QoryUI.Frame.account_menu email="dana@example.com" log_out="/log-out" />
            </:account>
          </QoryUI.Frame.top_bar>
        </:bar>
        <:side>
          <QoryUI.Frame.side_menu
            label="Main menu"
            groups={[
              %{key: "main", label: "Main", items: [
                %{key: "home", label: "Home", icon: "hero-squares-2x2", navigate: "/acme"},
                %{key: "people", label: "People", icon: "hero-users", navigate: "/acme/members", current: :parent,
                  pages: [
                    %{key: "members", label: "Members", navigate: "/acme/members", current: true},
                    %{key: "invitations", label: "Invitations", navigate: "/acme/invitations"}
                  ]}
              ]}
            ]}
            foot={[%{key: "settings", label: "Settings", icon: "hero-cog-6-tooth", navigate: "/acme/settings"}]}
          >
            <:brand><QoryUI.Frame.brand_menu name="Example" direction="up" /></:brand>
          </QoryUI.Frame.side_menu>
        </:side>
        The page
      </QoryUI.Frame.shell>

  It needs the hooks `Menu`, `Switcher` and `NavDrawer` (`priv/js/hooks.js`), and
  `QoryUI.Page.theme_script/1` in the page's head, which keeps a narrow menu narrow.
  """
  use Phoenix.Component
  use Gettext, backend: QoryUI.Gettext

  import QoryUI.Core

  alias Phoenix.LiveView.JS

  @doc """
  The frame around a page: the link past the bar, the bar, the side menu and the main column
  (`QoryUI.Page.content/1`), which holds the page. Below 768 px the side menu is a drawer,
  which the bar's button opens (`drawer` of `top_bar/1`). Without `side` the page stands
  under the bar alone.
  """
  attr :width, :string,
    required: true,
    doc: "the main column's, as `QoryUI.Page.content/1` has it"

  slot :bar, required: true, doc: "`top_bar/1`"
  slot :side, doc: "`side_menu/1`"

  slot :column,
    doc:
      "a second column, between the side menu and the page. The application lays it out: `#shell-content` then has the class `q-has-second`"

  slot :overlay, doc: "last in the frame: a dialog over all of it, such as a search"
  slot :inner_block, required: true, doc: "the page"

  def shell(assigns) do
    ~H"""
    <.skip_link />

    <div id="shell" class="min-h-dvh min-w-0 bg-base-100" phx-hook="NavDrawer">
      {render_slot(@bar)}

      <div :if={@side != []} class="drawer md:drawer-open">
        <input
          id="nav-drawer"
          type="checkbox"
          class="drawer-toggle"
          phx-update="ignore"
          tabindex="-1"
          aria-hidden="true"
        />

        <div class="drawer-side z-50 md:top-12 md:z-20 md:h-[calc(100dvh-3rem)]">
          <label for="nav-drawer" class="drawer-overlay" aria-hidden="true"></label>
          {render_slot(@side)}
        </div>

        <div
          id="shell-content"
          class={[
            "drawer-content flex min-h-[calc(100dvh-3rem)] min-w-0 flex-col",
            @column != [] && "q-has-second"
          ]}
          phx-mounted={JS.ignore_attributes(["inert"])}
        >
          {render_slot(@column)}
          <QoryUI.Page.content width={@width}>{render_slot(@inner_block)}</QoryUI.Page.content>
        </div>
      </div>

      <div :if={@side == []} id="shell-content" class="flex min-w-0 flex-col">
        <QoryUI.Page.content width={@width}>{render_slot(@inner_block)}</QoryUI.Page.content>
      </div>

      {render_slot(@overlay)}
    </div>
    """
  end

  @doc """
  The page's first link, shown on focus: it leads past the bar to the main column
  (`QoryUI.Page.content/1`).
  """
  def skip_link(assigns) do
    ~H"""
    <a
      id="skip-to-content"
      href="#main"
      phx-mounted={JS.ignore_attributes(["inert"])}
      class="btn btn-sm sr-only focus:not-sr-only focus:fixed focus:left-3 focus:top-3 focus:z-[70]"
    >
      {gettext("Skip to content")}
    </a>
    """
  end

  @doc """
  The top bar: 48 px, across the window. Its left says where the page is, its right what the
  person may do from anywhere.

  `crumbs` are the breadcrumb's segments, in order, the last one the page. Each is a map:

    * `label`: its words, a string or what `render_slot/1` returns. Required;
    * `navigate` or `patch`: where it leads. A segment with neither is plain text, and the
      last of them is marked as the page;
    * `id`: the id of the link or the text;
    * `title`: the whole of a name that may be cut, shown on hover;
    * `place`: `true` for a place, such as an organisation or a workspace: its name is the
      title of the whole segment;
    * `avatar`: `true` for an organisation, which is a place with the first letter of its
      name before it;
    * `menu`: the id of the `switcher/1` that its chevron opens, and `menu_label`, the
      chevron's name, by default "Switch organisation, current: " and the label;
    * `phone`: below 768 px the bar shows the last segment alone. `:keep` keeps this one too,
      with its chevron: give it to the segment whose menu a phone reaches nowhere else. An
      organisation before the page is then its first letter and the chevron.
      `:back` keeps a link that stands just before the last, as the way back to the page's
      parent. Not both in one breadcrumb: there is no room.

  Without `crumbs` the bar has no breadcrumb, for a page without a person.
  """
  attr :crumbs, :list, default: nil

  attr :page_base, :string,
    default: nil,
    doc:
      "the path the page is under, such as `/acme/production`: the switchers' links then carry the rest of the page's path as `?page=`, in place of any query. Without it a link stays as it is given"

  attr :drawer, :boolean,
    default: false,
    doc: "the page has a `side_menu/1`: below 768 px a button before the breadcrumb opens it"

  slot :start, doc: "before the breadcrumb, such as `brand_menu/1` on a page without a side menu"
  slot :menu, doc: "each `switcher/1` that a segment's chevron opens"
  slot :actions, doc: "at the right end, before the account menu"
  slot :account, doc: "`account_menu/1`"

  def top_bar(assigns) do
    ~H"""
    <header
      id="top-bar"
      aria-label={gettext("Top bar")}
      class="q-topbar"
      phx-mounted={JS.ignore_attributes(["inert"])}
    >
      <button
        :if={@drawer}
        id="nav-drawer-open"
        type="button"
        data-drawer-open
        class="btn btn-ghost btn-square btn-sm md:hidden"
        aria-label={gettext("Open menu")}
        aria-controls="sidebar"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.icon name="hero-bars-3" class="size-5" />
      </button>
      {render_slot(@start)}
      <.breadcrumb :if={@crumbs} crumbs={@crumbs} page_base={@page_base} menu={@menu} />

      <div class="flex-1"></div>

      <div class="flex flex-none items-center gap-1.5 md:gap-2">
        {render_slot(@actions)}
        {render_slot(@account)}
      </div>
    </header>
    """
  end

  attr :crumbs, :list, required: true
  attr :page_base, :string, required: true
  attr :menu, :list, required: true

  defp breadcrumb(assigns) do
    menus? = Enum.any?(assigns.crumbs, & &1[:menu])

    # The block that the Switcher hook drives, or, with no menu, the organisation's.
    block =
      cond do
        menus? -> "breadcrumb-menus"
        List.first(assigns.crumbs)[:avatar] -> "organisation-block"
        true -> nil
      end

    assigns = assign(assigns, menus?: menus?, block: block)

    ~H"""
    <nav id="breadcrumb" aria-label={gettext("Where you are")} class="q-trail-nav">
      <div
        :if={@block}
        id={@block}
        class="contents"
        phx-hook={@menus? && "Switcher"}
        data-page-base={@menus? && @page_base}
      >
        <.trail crumbs={@crumbs} />
        {render_slot(@menu)}
      </div>
      <.trail :if={!@block && @crumbs != []} crumbs={@crumbs} />
    </nav>
    """
  end

  attr :crumbs, :list, required: true

  defp trail(assigns) do
    assigns = assign(assigns, :segments, segments(assigns.crumbs))

    ~H"""
    <ol class="q-trail">
      <li
        :for={{crumb, at} <- @segments}
        class={[
          "q-trail-item",
          at.lead && "q-trail-lead",
          at.up && "q-trail-up",
          at.tile && "q-trail-tile"
        ]}
      >
        <span
          :if={!at.first}
          class={["q-trail-sep", !at.after_kept && "max-md:hidden"]}
          aria-hidden="true"
          phx-no-format
        >/</span>
        <.link
          :if={at.link}
          id={crumb[:id]}
          navigate={crumb[:navigate]}
          patch={crumb[:patch]}
          class="q-trail-link"
          title={at.place && crumb.label}
        >
          <.avatar :if={crumb[:avatar]} name={crumb.label} kind="organisation" size="xs" />
          <.icon :if={at.up} name="hero-chevron-left-micro" class="q-trail-back" /><span
            class="truncate"
            title={crumb[:title]}
          >{crumb.label}</span>
        </.link>
        <span
          :if={!at.link}
          id={crumb[:id]}
          class="q-trail-link q-trail-page"
          aria-current={at.last && "page"}
        >
          <span class="truncate" title={crumb[:title]}>{crumb.label}</span>
        </span>
        <button
          :if={crumb[:menu]}
          id={"#{crumb.menu}-button"}
          type="button"
          class="q-trail-chev"
          data-switcher-open
          aria-expanded="false"
          aria-controls={crumb.menu}
          aria-label={
            crumb[:menu_label] || gettext("Switch organisation, current: %{name}", name: crumb.label)
          }
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        >
          <.icon name="hero-chevron-up-down-micro" class="size-4" />
        </button>
      </li>
    </ol>
    """
  end

  # Each segment with what its place in the breadcrumb makes of it. A phone's bar hides those
  # that lead to the page (`q-trail-lead`) and shows the page's parent again (`q-trail-up`). Of
  # a kept organisation before the page it shows the tile (`q-trail-tile`).
  defp segments(crumbs) do
    last = length(crumbs) - 1
    kept = Enum.find_index(crumbs, &(&1[:phone] == :keep))

    for {crumb, i} <- Enum.with_index(crumbs) do
      link = is_binary(crumb[:navigate]) or is_binary(crumb[:patch])

      {crumb,
       %{
         first: i == 0,
         last: i == last,
         link: link,
         place: crumb[:place] || crumb[:avatar],
         lead: i < last and crumb[:phone] != :keep,
         up: i == last - 1 and link and crumb[:phone] == :back,
         tile: i < last and crumb[:avatar] == true and crumb[:phone] == :keep,
         after_kept: kept != nil and kept < i
       }}
    end
  end

  @doc """
  A menu to go from one place to another: a search, the places, and links at its foot. It
  opens from the chevron of the breadcrumb's segment whose `menu` is this `id`.

  `items` are the places, in their order, only those the reader may see:

    * `key`: unique in the menu, such as the slug;
    * `name` and `href`. The link loads the page afresh;
    * `current`: `true` for the place the page is in;
    * `words`: what the search reads, by default the name;
    * `id`: the link's id, by default the menu's id, `-switch-` and the key;
    * `children`: the places inside this one, such as an organisation's workspaces, each a
      map with the same keys; `[]` where it has none.

  With `children` the menu has two panels: the items, and beside them the children of the
  one pointed at. Without, it has one, under its segment of the breadcrumb.

  `links` are `%{key:, label:, icon:}` with `href` or `navigate`, each with the id of the
  menu and its key.

  `words` replaces any of the menu's texts, which are those of a menu of organisations:

    * `label`, the menu's name; `search` and `placeholder` of the search; `heading` of the
      items;
    * `none`, `one` and `other`, what a search left, `%{count}` the number in `other`.

  A menu with `children` gives these too, `%{name}` the name of the item in the first two:
  `show`, the name of the button that shows the children; `children`, their heading; `back`,
  a phone's way back to the items; `empty`, for an item with no children.
  """
  attr :id, :string, required: true
  attr :items, :list, required: true
  attr :links, :list, default: []
  attr :words, :map, default: %{}

  def switcher(assigns) do
    assigns =
      assign(assigns,
        two: Enum.any?(assigns.items, &is_list(&1[:children])),
        words: Map.merge(organisation_words(), assigns.words)
      )

    ~H"""
    <div
      id={@id}
      class={["q-switcher", if(@two, do: "q-switcher-two", else: "q-switcher-one")]}
      role="group"
      aria-label={@words.label}
      hidden
      phx-mounted={JS.ignore_attributes(["hidden", if(@two, do: "data-view", else: "style")])}
    >
      <div class="q-switcher-search">
        <.icon name="hero-magnifying-glass" class="size-4 flex-none text-faint" />
        <input
          id={"#{@id}-search"}
          type="text"
          autocomplete="off"
          spellcheck="false"
          aria-label={@words.search}
          aria-controls={"#{@id}-places"}
          placeholder={@words.placeholder}
        />
      </div>
      <div :if={@two} class="q-switcher-cols">
        <div id={"#{@id}-places"} class="q-switcher-list q-switcher-main" data-panel>
          <section class="q-switcher-group" data-group>
            <h3 id={"#{@id}-group"} class="q-switcher-heading">{@words.heading}</h3>
            <ul aria-labelledby={"#{@id}-group"}>
              <li
                :for={item <- @items}
                class="q-switcher-org"
                data-org={item.key}
                data-search={search_text(item)}
              >
                <.link
                  id={item_id(@id, item)}
                  href={item.href}
                  class="q-switcher-place"
                  aria-current={item[:current] && "true"}
                  data-switch
                >
                  <.avatar name={item.name} kind="organisation" size="xs" />
                  <.place_name item={item} />
                </.link>
                <button
                  type="button"
                  class="q-switcher-more"
                  aria-label={named(@words.show, item)}
                  aria-controls={"#{@id}-workspaces"}
                  aria-expanded={to_string(item[:current] == true)}
                  phx-mounted={JS.ignore_attributes(["aria-expanded"])}
                  data-show
                >
                  <.icon name="hero-chevron-right-micro" class="size-4" />
                </button>
              </li>
            </ul>
          </section>
          <.search_result id={@id} words={@words} />
        </div>
        <div id={"#{@id}-workspaces"} class="q-switcher-list q-switcher-side" data-panel>
          <%!-- A phone shows one panel at a time: this one leads back to the other. --%>
          <button type="button" class="q-switcher-place q-switcher-back" data-back>
            <.icon name="hero-chevron-left-micro" class="size-4 text-faint" />
            {@words.back}
          </button>
          <section
            :for={item <- @items}
            id={"#{@id}-of-#{item.key}"}
            data-workspaces={item.key}
            hidden={!item[:current]}
            phx-mounted={JS.ignore_attributes(["hidden"])}
          >
            <h3 id={"#{@id}-heading-#{item.key}"} class="q-switcher-heading">
              {named(@words.children, item)}
            </h3>
            <ul aria-labelledby={"#{@id}-heading-#{item.key}"}>
              <li :for={child <- item[:children] || []}>
                <.place id={@id} item={child} />
              </li>
              <li :if={item[:children] in [nil, []]}>
                <span class="q-switcher-place q-switcher-none">{@words.empty}</span>
              </li>
            </ul>
          </section>
        </div>
      </div>
      <div :if={!@two} id={"#{@id}-places"} class="q-switcher-list" data-panel>
        <h3 id={"#{@id}-heading"} class="q-switcher-heading">{@words.heading}</h3>
        <ul aria-labelledby={"#{@id}-heading"}>
          <li :for={item <- @items}><.place id={@id} item={item} /></li>
        </ul>
        <.search_result id={@id} words={@words} />
      </div>
      <div :if={@links != []} class="q-switcher-foot">
        <.link
          :for={link <- @links}
          id={"#{@id}-#{link.key}"}
          href={link[:href]}
          navigate={link[:navigate]}
          class="q-switcher-place"
        >
          <.icon name={link.icon} class="size-4 text-faint" />
          {link.label}
        </.link>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :item, :map, required: true

  defp place(assigns) do
    ~H"""
    <.link
      id={item_id(@id, @item)}
      href={@item.href}
      class="q-switcher-place"
      aria-current={@item[:current] && "true"}
      data-switch
      data-search={search_text(@item)}
    >
      <.place_name item={@item} />
    </.link>
    """
  end

  attr :item, :map, required: true

  defp place_name(assigns) do
    ~H"""
    <span class="truncate" title={@item.name}>{@item.name}</span>
    <.icon
      :if={@item[:current]}
      name="hero-check-micro"
      class="ml-auto size-4 flex-none text-accent"
    />
    """
  end

  attr :id, :string, required: true
  attr :words, :map, required: true

  # What the search left, said by the Switcher hook in these words.
  defp search_result(assigns) do
    ~H"""
    <p id={"#{@id}-empty"} class="q-switcher-empty" hidden>{@words.none}</p>
    <p
      id={"#{@id}-status"}
      role="status"
      class="sr-only"
      data-none={@words.none}
      data-one={@words.one}
      data-other={@words.other}
    >
    </p>
    """
  end

  defp organisation_words do
    %{
      label: gettext("Switch organisation"),
      search: gettext("Find an organisation"),
      placeholder: gettext("Find an organisation…"),
      heading: gettext("Your organisations"),
      none: gettext("No organisation matches."),
      one: gettext("1 organisation matches."),
      other: gettext("%{count} organisations match.", count: "%{count}")
    }
  end

  defp item_id(id, item), do: item[:id] || "#{id}-switch-#{item.key}"

  defp named(words, item), do: String.replace(words, "%{name}", item.name)

  defp search_text(item) do
    (item[:words] || [item.name])
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> String.downcase()
  end

  @doc """
  The side menu: the application's pages in groups, then, at its foot, further entries, the
  product's menu and the button that makes it narrow. It stands in `side` of `shell/1`.

  `groups` are `%{key:, items:}`, each a navigation, with `heading` over its items or none, and
  `label`, its name for a screen reader: by default the heading, else the first entry's
  label. A group without items is not drawn. `foot` is a list of entries. An entry is a map:

    * `key`, `label` and `icon`. The link's id is `nav-` and the key;
    * `navigate` or `href`, where it leads. `external: true` marks a link to another
      application, which opens in the same tab;
    * `current`: `true` for the page itself, `:parent` for an entry that the page is under;
    * `pages`: the pages of the entry, `%{key:, label:, navigate:}`, with `current: true` on the
      page itself, or `:parent` on one that the page is under. They show while the entry is
      `:parent`, so its link leads to the first of them;
    * `title`: a longer name, for the tooltip and a screen reader;
    * `end`: what stands at its end, `%{text:}`, with `title`, its tooltip, `id`, and
      `dot: true` for a live dot before it.

  Narrow, from 768 px, it shows the icons alone: no heading, page or `end`. The choice is kept
  in the browser. Below 768 px it is a drawer, never narrow.
  """
  attr :label, :string, required: true, doc: "its name"
  attr :groups, :list, required: true
  attr :foot, :list, default: []

  attr :shortcut, :string,
    default: nil,
    doc:
      "a key that makes it narrow and wide, such as `[`. Give one only where the reader can turn single-key shortcuts off (`phx:set-shortcuts`)"

  slot :head, doc: "the drawer's head, beside its close button"
  slot :above, doc: "above the groups"
  slot :below, doc: "below the groups"
  slot :brand, required: true, doc: "`brand_menu/1`, with `direction=\"up\"`"
  slot :under, doc: "a line under the product's menu"

  def side_menu(assigns) do
    ~H"""
    <aside
      id="sidebar"
      aria-label={@label}
      class="q-sidebar"
      phx-mounted={JS.ignore_attributes(["role", "aria-modal"])}
    >
      <div class="q-drawer-head">
        {render_slot(@head)}
        <button
          type="button"
          data-drawer-close
          class="btn btn-ghost btn-square"
          aria-label={gettext("Close menu")}
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </div>

      <div class="q-sidebar-body">
        {render_slot(@above)}
        <nav
          :for={group <- @groups}
          :if={group.items != []}
          class="q-nav-group"
          aria-label={group[:label] || group[:heading] || hd(group.items).label}
          id={"nav-group-#{group.key}"}
        >
          <p :if={group[:heading]} class="q-nav-heading" aria-hidden="true">{group.heading}</p>
          <.side_entry :for={entry <- group.items} entry={entry} />
        </nav>
        {render_slot(@below)}
      </div>

      <div class="q-sidebar-foot">
        <.side_entry :for={entry <- @foot} entry={entry} />
        <div id="brand-foot" class="q-brand-row">
          {render_slot(@brand)}
          <button
            id="sidebar-collapse"
            type="button"
            class="q-collapse tooltip tooltip-right"
            data-sidebar-collapse
            data-tip={gettext("Collapse sidebar")}
            data-label={gettext("Collapse sidebar")}
            data-label-folded={gettext("Expand sidebar")}
            aria-label={gettext("Collapse sidebar")}
            aria-keyshortcuts={@shortcut}
            phx-mounted={JS.ignore_attributes(["aria-label", "data-tip"])}
          >
            <.icon name="hero-chevron-double-left-micro" class="q-collapse-icon size-4" />
          </button>
        </div>
        {render_slot(@under)}
      </div>
    </aside>
    """
  end

  attr :entry, :map, required: true

  defp side_entry(assigns) do
    parent = assigns.entry[:current] == :parent
    pages = if(parent, do: assigns.entry[:pages]) || []
    assigns = assign(assigns, parent: parent, pages: pages)

    ~H"""
    <.link
      id={"nav-#{@entry.key}"}
      navigate={@entry[:navigate]}
      href={@entry[:href]}
      aria-current={current(@entry[:current])}
      aria-label={@entry[:title]}
      title={@entry[:title]}
      data-title={@entry[:title]}
      class={["q-nav-item", @parent && "q-nav-parent", @pages != [] && "q-nav-area"]}
      phx-mounted={JS.ignore_attributes(["title"])}
    >
      <.icon name={@entry.icon} class="q-nav-icon size-[18px]" />
      <span class="q-nav-text">{@entry.label}</span>
      <span
        :if={at_end = @entry[:end]}
        id={at_end[:id]}
        class={["q-nav-count", at_end[:dot] && "text-info-soft-content"]}
        title={at_end[:title]}
      >
        <span :if={at_end[:dot]} class="q-dot q-ripple !size-1.5" aria-hidden="true"></span>
        {at_end.text}
      </span>
      <.icon
        :if={@entry[:external]}
        name="hero-arrow-top-right-on-square-micro"
        class="q-nav-out ml-auto size-3.5 flex-none text-faint"
      />
    </.link>
    <div :if={@pages != []} class="q-nav-pages">
      <.link
        :for={page <- @pages}
        id={"nav-#{@entry.key}-#{page.key}"}
        navigate={page.navigate}
        aria-current={current(page[:current])}
        class="q-nav-item q-nav-page"
      >
        <span class="q-nav-text">{page.label}</span>
      </.link>
    </div>
    """
  end

  defp current(:parent), do: "true"
  defp current(current), do: current && "page"

  @doc """
  The account menu at the right end of the top bar: the person's address over `note`, the
  links of the account, the theme, further links, and Log out.

  `links` and `more_links` are `%{key:, label:, icon:, href:}`; a link's id is `user-menu-`
  and its key.
  """
  attr :email, :string, required: true

  attr :note, :string,
    doc: "the line under the address, by default \"Your personal account\"; `nil` for none"

  attr :links, :list, default: [], doc: "after the address"
  attr :more_links, :list, default: [], doc: "after the theme"
  attr :log_out, :string, required: true, doc: "the path that `DELETE` logs the person out at"

  def account_menu(assigns) do
    assigns = assign_new(assigns, :note, fn -> gettext("Your personal account") end)

    ~H"""
    <div
      id="user-menu"
      class="dropdown dropdown-end"
      phx-hook="Menu"
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id="user-menu-button"
        type="button"
        class="btn btn-ghost btn-keep h-9 min-h-0 min-w-9 rounded-full p-0.5 aria-expanded:bg-base-300"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={gettext("Account menu, %{email}", email: @email)}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.avatar name={@email} kind="self" size="md" />
      </button>
      <ul
        class="menu menu-sm dropdown-content right-0 top-full mt-1.5 w-64"
        role="menu"
        aria-label={gettext("Account")}
      >
        <li role="presentation">
          <div class="grid cursor-default grid-flow-row gap-0 px-2 pb-2 pt-1.5 hover:bg-transparent">
            <span class="truncate font-medium" title={@email}>{@email}</span>
            <span :if={@note} id="user-menu-account" class="truncate text-xs/4 text-faint">
              {@note}
            </span>
          </div>
        </li>
        <li :if={@links != []} class="menu-divider" role="separator"></li>
        <.account_link :for={link <- @links} link={link} />
        <li class="menu-divider" role="separator"></li>
        <li role="none" class="q-theme-row">
          <div role="group" aria-labelledby="user-menu-theme" class="hover:bg-transparent">
            <span id="user-menu-theme" class="flex items-center gap-2">
              <.icon name="hero-swatch" class="size-4" /> {gettext("Theme")}
            </span>
            <span class="q-theme-seg">
              <button
                :for={
                  {theme, label} <- [
                    {"system", gettext("Auto")},
                    {"light", gettext("Light")},
                    {"dark", gettext("Dark")}
                  ]
                }
                id={"theme-menu-#{theme}"}
                type="button"
                role="menuitemradio"
                tabindex="-1"
                phx-click={JS.dispatch("phx:set-theme")}
                phx-mounted={JS.ignore_attributes(["aria-checked"])}
                data-phx-theme={theme}
                aria-checked="false"
              >
                {label}
              </button>
            </span>
          </div>
        </li>
        <.account_link :for={link <- @more_links} link={link} />
        <li class="menu-divider" role="separator"></li>
        <li role="none">
          <.link
            href={@log_out}
            method="delete"
            role="menuitem"
            tabindex="-1"
            id="user-menu-log-out"
          >
            <.icon name="hero-arrow-right-start-on-rectangle" class="size-4" /> {gettext("Log out")}
          </.link>
        </li>
      </ul>
    </div>
    """
  end

  attr :link, :map, required: true

  defp account_link(assigns) do
    ~H"""
    <li role="none">
      <.link href={@link.href} role="menuitem" tabindex="-1" id={"user-menu-#{@link.key}"}>
        <.icon name={@link.icon} class="size-4" /> {@link.label}
      </.link>
    </li>
    """
  end

  @doc """
  The product's menu, on the brand: the mark and the product's name (`name`), cut with an
  ellipsis where it is too long and whole on hover. It opens downward from the bar, or
  upward from the foot of the side menu. It holds what is about the product, not about the
  person. Without entries it is the mark and the name, and nothing opens.

      <QoryUI.Frame.brand_menu name="Example">
        <:item id="brand-menu-docs" href="/docs" icon="hero-book-open">Docs</:item>
        <:item separator />
        <:item id="brand-menu-source" href="https://example.com" icon="hero-code-bracket-micro" external>
          Source
        </:item>
      </QoryUI.Frame.brand_menu>
  """
  attr :name, :string, required: true, doc: "the product's name"
  attr :direction, :string, default: "down", values: ~w(up down)

  slot :item, doc: "an entry: a link; a rule (`separator`); or, without `href`, plain content" do
    attr :id, :string, doc: "the link's id, or the plain entry's"
    attr :href, :string
    attr :icon, :string
    attr :external, :boolean, doc: "a link that opens in a new tab, and is marked so"
    attr :separator, :boolean
    attr :class, :string, doc: "of the entry's `li`"
  end

  def brand_menu(%{item: []} = assigns) do
    ~H"""
    <div id="brand-menu" class="q-brand">
      <span class="q-brand-btn" title={@name}>
        <.logo_mark class="size-[18px]" />
        <span class="q-brand-name" aria-hidden="true">{@name}</span>
        <span class="sr-only">{@name}</span>
      </span>
    </div>
    """
  end

  def brand_menu(assigns) do
    ~H"""
    <div
      id="brand-menu"
      class={["q-brand dropdown", @direction == "up" && "dropdown-top"]}
      phx-hook="Menu"
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id="brand-menu-button"
        type="button"
        class="q-brand-btn"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={gettext("%{product} menu", product: @name)}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.logo_mark class="size-[18px]" />
        <span class="q-brand-name" title={@name}>{@name}</span>
        <.icon
          name={if @direction == "up", do: "hero-chevron-up-micro", else: "hero-chevron-down-micro"}
          class="q-brand-chev size-4"
        />
      </button>
      <ul
        class={[
          "menu menu-sm dropdown-content w-56",
          if(@direction == "up", do: "left-0 bottom-full mb-1.5", else: "left-0 top-full mt-1.5")
        ]}
        role="menu"
        aria-label={@name}
      >
        <%= for item <- @item do %>
          <li :if={item[:separator]} class={["menu-divider", item[:class]]} role="separator"></li>
          <li :if={item[:href]} role="none" {Map.take(item, [:class])}>
            <.link
              href={item.href}
              target={item[:external] && "_blank"}
              rel={item[:external] && "noopener"}
              role="menuitem"
              tabindex="-1"
              id={item[:id]}
            >
              <.icon :if={item[:icon]} name={item.icon} class="size-4" /> {render_slot(item)}
              <.icon
                :if={item[:external]}
                name="hero-arrow-top-right-on-square-micro"
                class="ml-auto size-3.5 text-faint"
              />
            </.link>
          </li>
          <li :if={!item[:separator] && !item[:href]} role="none" {Map.take(item, [:id, :class])}>
            {render_slot(item)}
          </li>
        <% end %>
      </ul>
    </div>
    """
  end
end

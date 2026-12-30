defmodule QoryUI.Lists do
  @moduledoc """
  A list and its controls: `table/1` with a row's menu (`row_menu/1`) and a confirmation in
  its place (`inline_confirm/1`), and the bar above it: `views/1`, `list_search/1`,
  `filter_menu/1`, `sort_menu/1` and `filter_tokens/1`. A list with no row shows
  `QoryUI.Core.empty_state/1`.
  """
  use Phoenix.Component
  use Gettext, backend: QoryUI.Gettext

  import QoryUI.Core
  import QoryUI.RichText, only: [rich: 1]

  alias Phoenix.LiveView.JS

  @doc """
  Renders a table inside a focusable scroll region, one line a
  row: its title the only strong text, every other cell small and muted.

  A column says what its cells are with `kind`: `"title"` for the row's name (14 px,
  medium, the text colour; a secondary word inside it takes `q-side`), `"hot"` for the
  one fact that needs someone, `"faint"` for what is tertiary, `"num"` for a count
  (right-aligned, tabular). `from` hides a column while the table is narrower than a width
  (`"sm"` 600 px, `"md"` 1000 px, `"lg"` 1300 px), so a table in a narrow pane reflows as
  on a narrow screen. A row's actions are its last column: a text action for the one
  thing a row's state asks for, and the rest in a `row_menu/1`; never a bordered button
  on every row, and never red outside a confirmation. A row asked to confirm an act on it
  (`confirming`, the row's id) shows the `confirm` slot in place of its cells, an
  `inline_confirm/1`, in one cell across the row; where the table is wider than its box,
  the confirmation stays in the box's view however far the table is scrolled sideways.

  A column's header cell holds its `label`, as text. Where it holds a control instead, as
  a leading column of checkboxes holds one that selects every row, the column takes a
  `key` and a `header` slot with that key as its `col` gives the cell's content in place
  of the label.

  ## Examples

      <.table id="users" label="Users" rows={@users}>
        <:col :let={user} label="Name" kind="title">{user.name}</:col>
        <:col :let={user} label="Joined" from="sm">{user.joined}</:col>
      </.table>

      <.table id="keys" label="Access keys" rows={@keys}>
        <:header col="pick">
          <input type="checkbox" aria-label="Select every key" phx-click="select_all" />
        </:header>
        <:col :let={key} key="pick">
          <input type="checkbox" aria-label={key.name} phx-click="select" phx-value-id={key.id} />
        </:col>
        <:col :let={key} label="Name" kind="title">{key.name}</:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the accessible name of the scroll region"
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"
  attr :row_class, :any, default: nil, doc: "a function from a row to extra classes"
  attr :class, :any, default: nil

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
    attr :sr_label, :string, doc: "a header for a screen reader only, for a column of icons"
    attr :class, :string
    attr :kind, :string, doc: "title, hot, faint or num"
    attr :from, :string, doc: "sm, md or lg: the table width from which the column shows"
    attr :key, :string, doc: "the name a `header` slot gives the column by"
  end

  slot :header,
    doc: "the content of a column's header cell in place of its label, as a checkbox" do
    attr :col, :string, required: true, doc: "the `key` of the column"
  end

  slot :action, doc: "the slot for showing user actions in the last table column"

  attr :confirming, :string,
    default: nil,
    doc: "the id of the row that is asking to confirm an act on it (`confirm` slot)"

  slot :confirm,
    doc:
      "what the row `confirming` names shows in place of its cells: an `inline_confirm/1`, given the row"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <div
      class={["q-tbl overflow-x-auto rounded-box border border-line bg-base-100 shadow-xs", @class]}
      tabindex="0"
      role="region"
      aria-label={@label}
    >
      <table class="table">
        <thead>
          <tr>
            <th
              :for={col <- @col}
              scope="col"
              class={[head_class(col), col[:class]]}
            >
              {if header = col_header(@header, col),
                do: render_slot(header),
                else: col[:label]}<span :if={col[:sr_label]} class="sr-only">{col[:sr_label]}</span>
            </th>
            <th :if={@action != []} scope="col" class="w-px">
              <span class="sr-only">{gettext("Actions")}</span>
            </th>
          </tr>
        </thead>
        <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
          <tr
            :for={row <- @rows}
            id={@row_id && @row_id.(row)}
            class={[
              @row_class && @row_class.(row),
              confirming?(@confirming, @row_id, row) && "q-confirming"
            ]}
          >
            <td
              :if={confirming?(@confirming, @row_id, row)}
              colspan={length(@col) + if(@action != [], do: 1, else: 0)}
              class="q-confirm-cell"
            >
              <div class="q-confirm-view">{render_slot(@confirm, @row_item.(row))}</div>
            </td>
            <td
              :for={col <- @col}
              :if={!confirming?(@confirming, @row_id, row)}
              phx-click={@row_click && @row_click.(row)}
              class={[@row_click && "cursor-pointer", col_class(col), col[:class]]}
            >
              {render_slot(col, @row_item.(row))}
            </td>
            <td
              :if={@action != [] && !confirming?(@confirming, @row_id, row)}
              class="cell-actions w-px text-right"
            >
              <div class="flex items-center justify-end gap-1">
                <%= for action <- @action do %>
                  {render_slot(action, @row_item.(row))}
                <% end %>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp col_header(headers, %{key: key}) when is_binary(key),
    do: Enum.find(headers, &(&1[:col] == key))

  defp col_header(_headers, _col), do: nil

  defp confirming?(nil, _row_id, _row), do: false

  defp confirming?(_id, nil, _row), do: false

  defp confirming?(id, row_id, row), do: row_id.(row) == id

  @doc """
  Renders a confirmation in place, where the act was asked for: never an overlay.
  A row of a table becomes one (`table/1`'s `confirming`
  and `confirm` slot), and so does a control elsewhere on a page, such as a danger zone's line.

  It reads as one line that wraps: the question in the text colour ("Delete
  ci-token?"), what happens in a muted sentence, then its button, red for what cannot
  be undone ("Yes, delete"), and Cancel, which leads back (`cancel`, a patch) and takes
  the focus as it shows, so Enter does not act by mistake; Escape cancels too. The group
  is named by its question and described by the sentence (`id`-sub), so a screen reader
  says what happens, "This cannot be undone." included, as Cancel takes the focus.
  Where the act is itself a cancelling, `cancel_label` names the way back instead ("Keep
  it"), so the two buttons don't both say cancel.

      <.inline_confirm id="key-1-confirm" question="Delete ci-token?" cancel={@list}>
        What uses the key stops working. This cannot be undone.
        <:action>
          <.button variant="danger" size="xs" phx-click="delete_key" loading_text="Deleting">
            Yes, delete
          </.button>
        </:action>
      </.inline_confirm>
  """
  attr :id, :string, required: true

  attr :question, :any,
    required: true,
    doc: "the question, text or rich text (`QoryUI.RichText`)"

  attr :cancel, :any,
    required: true,
    doc: "where Cancel leads: a path to patch to, or a JS command"

  attr :class, :any, default: nil

  attr :cancel_label, :string,
    default: nil,
    doc:
      "the words of the button that leads back, where Cancel would be ambiguous; Cancel unless given"

  slot :inner_block, doc: "what happens, one or two short sentences"
  slot :action, required: true, doc: "the button that acts"

  def inline_confirm(assigns) do
    assigns =
      assign(
        assigns,
        sub?: not blank_slot?(assigns.inner_block),
        cancel_js:
          if(is_binary(assigns.cancel), do: JS.patch(assigns.cancel), else: assigns.cancel)
      )

    ~H"""
    <div
      id={@id}
      role="group"
      aria-labelledby={"#{@id}-question"}
      aria-describedby={@sub? && "#{@id}-sub"}
      class={["q-confirm", @class]}
      phx-window-keydown={@cancel_js}
      phx-key="Escape"
    >
      <div class="q-confirm-what">
        <p id={"#{@id}-question"} class="q-confirm-q"><.rich text={@question} /></p>
        <p :if={@sub?} id={"#{@id}-sub"} class="q-confirm-sub">
          {render_slot(@inner_block)}
        </p>
      </div>
      <div class="q-confirm-act">
        {render_slot(@action)}
        <button
          id={"#{@id}-cancel"}
          type="button"
          class="btn btn-xs"
          phx-click={@cancel_js}
          phx-mounted={JS.focus()}
        >
          {@cancel_label || gettext("Cancel")}
        </button>
      </div>
    </div>
    """
  end

  # A head cell takes its column's alignment and width, not the look of its cells.
  defp head_class(col) do
    [col[:kind] == "num" && "q-num", from_class(col[:from])]
  end

  defp col_class(col) do
    [
      case col[:kind] do
        "title" -> "q-td-title"
        "hot" -> "q-hot"
        "faint" -> "q-faint"
        "num" -> "q-num"
        _ -> nil
      end,
      from_class(col[:from])
    ]
  end

  defp from_class("sm"), do: "q-from-sm"

  defp from_class("md"), do: "q-from-md"

  defp from_class("lg"), do: "q-from-lg"

  defp from_class(_from), do: nil

  @doc """
  The ⋯ menu of a row: the actions a row offers beyond its one text action, under the
  `Menu` hook. The list floats in the top layer (`data-float`), so the table's scroll
  region never clips it. Its items are `menu_item/1`, with `menu_heading/1` and
  `menu_divider/1` between them. A menu with no item shows no trigger.

      <.row_menu id={"key-\#{key.id}-menu"} label={"Actions for \#{key.name}"}>
        <.menu_item patch={rotate_path}>Rotate…</.menu_item>
      </.row_menu>
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the trigger's accessible name, naming the row"
  attr :title, :string, default: nil, doc: "the trigger's tooltip, where it has one"
  attr :class, :any, default: nil
  slot :inner_block

  def row_menu(assigns) do
    assigns = assign(assigns, :items?, not blank_slot?(assigns.inner_block))

    ~H"""
    <div
      :if={@items?}
      id={@id}
      class={["q-rowmenu dropdown dropdown-end", @class]}
      phx-hook="Menu"
      data-float
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id={"#{@id}-button"}
        type="button"
        class="q-rowmenu-btn btn btn-ghost btn-xs btn-square"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={@label}
        title={@title}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.icon name="hero-ellipsis-horizontal-micro" class="size-4" />
      </button>
      <ul
        class="q-rowmenu-list menu menu-sm dropdown-content"
        role="menu"
        aria-label={@label}
        popover="manual"
        phx-mounted={JS.ignore_attributes(["style"])}
      >
        {render_slot(@inner_block)}
      </ul>
    </div>
    """
  end

  # Whether a slot renders nothing but whitespace: absent, or each of its items left out
  # by its `:if`. It renders the slot on its own, apart from the template's render, so the
  # menu's markup keeps its change tracking.
  defp blank_slot?([]), do: true

  defp blank_slot?(slot) do
    assigns = %{slot: slot}

    ~H"{render_slot(@slot)}"
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
    |> String.trim()
    |> Kernel.==("")
  end

  @doc """
  An item of a menu (`row_menu/1`, `filter_menu/1`, `sort_menu/1`): a link when given
  `navigate`, `patch` or `href`, else a button: `type="submit"`, with `name` and
  `value`, for one that sends the form it is in. `checked` makes it one of a set
  (`menuitemradio`, or `menuitemcheckbox` with `multiple`) with its mark; `hint` is a
  faint line under its words. It is never red: a destructive act opens its confirm
  dialog, which is.
  """
  attr :rest, :global, include: ~w(href navigate patch method disabled name value)
  attr :type, :string, default: "button", values: ~w(button submit)
  attr :checked, :any, default: nil, doc: "true or false for one of a set; nil for an act"
  attr :multiple, :boolean, default: false
  attr :hint, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def menu_item(assigns) do
    assigns =
      assign(assigns,
        role:
          cond do
            is_nil(assigns.checked) -> "menuitem"
            assigns.multiple -> "menuitemcheckbox"
            true -> "menuitemradio"
          end,
        link?: assigns.rest[:href] || assigns.rest[:navigate] || assigns.rest[:patch]
      )

    ~H"""
    <li role="none" class={["q-mi", @hint && "q-mi-hint", @class]}>
      <.link
        :if={@link?}
        role={@role}
        tabindex="-1"
        aria-checked={!is_nil(@checked) && to_string(@checked)}
        {@rest}
      >
        <.menu_check :if={!is_nil(@checked)} checked={@checked} />
        <span class="q-mi-t">{render_slot(@inner_block)}<span :if={@hint}>{@hint}</span></span>
      </.link>
      <button
        :if={!@link?}
        type={@type}
        role={@role}
        tabindex="-1"
        aria-checked={!is_nil(@checked) && to_string(@checked)}
        data-menu-close
        {@rest}
      >
        <.menu_check :if={!is_nil(@checked)} checked={@checked} />
        <span class="q-mi-t">{render_slot(@inner_block)}<span :if={@hint}>{@hint}</span></span>
      </button>
    </li>
    """
  end

  attr :checked, :boolean, required: true

  defp menu_check(assigns) do
    ~H"""
    <span class="q-mi-ck" aria-hidden="true">
      <.icon :if={@checked} name="hero-check-micro" class="size-4" />
    </span>
    """
  end

  @doc "A menu's heading: what the items under it are about, and an optional faint line."
  attr :title, :string, required: true
  attr :sub, :string, default: nil

  def menu_heading(assigns) do
    ~H"""
    <li role="presentation" class="q-mh">
      <span class="q-mh-t">{@title}</span>
      <span :if={@sub} class="q-mh-s">{@sub}</span>
    </li>
    """
  end

  @doc "A rule between two groups of a menu's items."
  def menu_divider(assigns) do
    ~H"""
    <li role="separator" class="menu-divider"></li>
    """
  end

  @doc """
  A row's state in words, said only when it is not the usual one ("Rotated",
  "Suspended", "Revoked 2 Sept"). Plain muted text; `hot` lifts it to the text colour
  with a dot of `tone` for a state that needs someone. Never a pill.
  """
  attr :id, :string, default: nil
  attr :hot, :boolean, default: false
  attr :tone, :string, default: "warning", values: ~w(warning error info)
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def state_word(assigns) do
    ~H"""
    <span id={@id} class={["q-stw", @hot && "q-stw-hot q-stw-#{@tone}", @class]}>
      <span :if={@hot} class="q-stw-dot" aria-hidden="true"></span>{render_slot(@inner_block)}
    </span>
    """
  end

  @doc """
  A list's views, as tabs over it: a few stored filters, each a link with its count, the
  current one marked `aria-current="page"`.

      <.views label="Views">
        <:view patch={~p"/members"} count={50} current>All</:view>
      </.views>
  """
  attr :id, :string, default: nil
  attr :label, :string, required: true

  slot :view, required: true do
    attr :id, :string
    attr :patch, :string
    attr :navigate, :string
    attr :count, :any
    attr :current, :boolean
  end

  def views(assigns) do
    ~H"""
    <nav id={@id} class="q-views" aria-label={@label}>
      <.link
        :for={view <- @view}
        id={view[:id]}
        patch={view[:patch]}
        navigate={view[:navigate]}
        aria-current={view[:current] && "page"}
      >
        {render_slot(view)}<span :if={view[:count]} class="q-views-n">{view[:count]}</span>
      </.link>
    </nav>
    """
  end

  @doc """
  A list's search: one field, sent as the reader types (`change`, 200 ms after they stop)
  and on Enter. Its value lives in the page's URL, which the page patches. `live={false}`
  sends it on Enter only, for a query whose words are read as a whole (qualifiers such as
  `state:failed`, which the page turns into filters).
  """
  attr :id, :string, required: true
  attr :name, :string, default: "q"
  attr :value, :string, default: nil
  attr :label, :string, required: true
  attr :placeholder, :string, default: nil
  attr :change, :string, default: "search", doc: "the event the form sends"
  attr :live, :boolean, default: true
  attr :class, :any, default: nil

  def list_search(assigns) do
    ~H"""
    <form
      id={@id}
      class={["q-find", @class]}
      role="search"
      phx-change={@live && @change}
      phx-submit={@change}
      novalidate
    >
      <label>
        <.icon name="hero-magnifying-glass" class="q-find-i size-4" />
        <span class="sr-only">{@label}</span>
        <input
          id={"#{@id}-input"}
          type="search"
          name={@name}
          value={@value}
          placeholder={@placeholder || @label}
          autocomplete="off"
          spellcheck="false"
          phx-debounce={@live && "200"}
          enterkeyhint="search"
          class="input input-sm"
        />
      </label>
    </form>
    """
  end

  @doc """
  The one Filter menu of a list: its sections, each a heading and the values that narrow
  the list by it, as `menu_item/1`s (`checked` and `multiple`); what is chosen shows under
  the bar as `filter_tokens/1`. `count` is how many filters are on.

  A list whose sections hold more values than a menu can (hundreds or thousands) gives
  `section`s instead: the menu is then a dialog that
  lists the sections, each with the word the query writes it with (`qualifier`) or what it
  is set to (`value`), and opens the one chosen in its place, with a way back. A section's
  content is the slot's: a form that searches its values on the server and sets the
  filter. Moving between the two is done in
  the browser (`Phoenix.LiveView.JS`), so a section opens at once and stays open while
  the page patches. A section marked `rail` is one the page's rail does from 1280 px, and
  shows only below it.

  `label` is what the button says and what names the menu; it is Filter unless given.
  The list of a menu without sections floats under the button, right edges aligned;
  with `start`, it opens under the button, left edges aligned, for a menu at the start of
  its bar.
  """
  attr :id, :string, required: true
  attr :count, :integer, default: 0

  attr :label, :string,
    default: nil,
    doc: "what the button says, and the menu's name; Filter unless given"

  attr :start, :boolean, default: false, doc: "true: the list under the button's left edge"

  slot :inner_block

  slot :section do
    attr :key, :string, required: true
    attr :label, :string, required: true
    attr :icon, :string, required: true
    attr :qualifier, :string
    attr :value, :string
    attr :rail, :boolean
  end

  def filter_menu(%{section: [_ | _]} = assigns) do
    ~H"""
    <div
      id={@id}
      class="q-listmenu q-fm dropdown dropdown-end"
      phx-hook="Menu"
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id={"#{@id}-button"}
        type="button"
        class="btn btn-sm"
        aria-controls={"#{@id}-panel"}
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
        phx-click={
          JS.show(to: "##{@id}-sections")
          |> JS.hide(to: "##{@id}-panel .q-fm-section")
        }
      >
        <.icon name="hero-funnel" class="size-4 text-faint" />{filter_label(@label)}
        <span :if={@count > 0} class="q-listmenu-n">{@count}</span>
      </button>
      <div
        id={"#{@id}-panel"}
        role="group"
        aria-label={filter_label(@label)}
        class="dropdown-content q-fm-panel"
        tabindex="-1"
      >
        <div id={"#{@id}-sections"} class="q-fm-sections">
          <p class="q-fm-h" aria-hidden="true">{gettext("Filter by")}</p>
          <button
            :for={section <- @section}
            id={"#{@id}-open-#{section.key}"}
            type="button"
            class={["q-fm-opt", section[:rail] && "q-norail"]}
            aria-describedby={section[:value] && "#{@id}-value-#{section.key}"}
            phx-click={
              JS.show(to: "##{@id}-section-#{section.key}")
              |> JS.hide(to: "##{@id}-sections")
              |> JS.focus_first(to: "##{@id}-body-#{section.key}")
            }
          >
            <.icon name={section.icon} class="size-3.5" />
            <span class="q-fm-label">{section.label}</span>
            <span
              :if={section[:value]}
              id={"#{@id}-value-#{section.key}"}
              class="q-fm-value"
              title={section[:value]}
            >
              {section[:value]}
            </span>
            <span :if={!section[:value] && section[:qualifier]} class="q-fm-meta" aria-hidden="true">
              {section.qualifier}:
            </span>
          </button>
        </div>
        <div
          :for={section <- @section}
          id={"#{@id}-section-#{section.key}"}
          class="q-fm-section hidden"
          role="group"
          aria-labelledby={"#{@id}-title-#{section.key}"}
        >
          <div class="q-fm-head">
            <button
              type="button"
              class="q-fm-back"
              aria-label={gettext("Back to every filter")}
              phx-click={
                JS.show(to: "##{@id}-sections")
                |> JS.focus(to: "##{@id}-open-#{section.key}")
                |> JS.hide(to: "##{@id}-section-#{section.key}")
              }
            >
              <.icon name="hero-chevron-left-micro" class="size-4" />
            </button>
            <p id={"#{@id}-title-#{section.key}"} class="q-fm-title">{section.label}</p>
          </div>
          <div id={"#{@id}-body-#{section.key}"}>{render_slot(section)}</div>
        </div>
      </div>
    </div>
    """
  end

  def filter_menu(assigns) do
    ~H"""
    <div
      id={@id}
      class={["q-listmenu dropdown", !@start && "dropdown-end"]}
      phx-hook="Menu"
      data-float={!@start}
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id={"#{@id}-button"}
        type="button"
        class="btn btn-sm"
        aria-haspopup="menu"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.icon name="hero-funnel" class="size-4 text-faint" />{filter_label(@label)}
        <span :if={@count > 0} class="q-listmenu-n">{@count}</span>
      </button>
      <ul
        class="q-rowmenu-list q-listmenu-list menu menu-sm dropdown-content"
        role="menu"
        aria-label={filter_label(@label)}
        popover={!@start && "manual"}
        phx-mounted={JS.ignore_attributes(["style"])}
      >
        {render_slot(@inner_block)}
      </ul>
    </div>
    """
  end

  defp filter_label(nil), do: gettext("Filter")

  defp filter_label(label), do: label

  @doc """
  A list's Sort: the orders it can be read in, as `menu_item/1`s with `checked`; the
  trigger names the order in force, in words short enough for a button (`label`, else
  `current`), and in full for a screen reader.
  """
  attr :id, :string, required: true
  attr :current, :string, required: true, doc: "the order in force, in words"
  attr :label, :string, default: nil, doc: "the order in force as the button says it"
  slot :inner_block, required: true

  def sort_menu(assigns) do
    ~H"""
    <div
      id={@id}
      class="q-listmenu dropdown dropdown-end"
      phx-hook="Menu"
      data-float
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id={"#{@id}-button"}
        type="button"
        class="btn btn-sm"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={gettext("Sort: %{order}", order: @current)}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.icon name="hero-arrows-up-down" class="size-4 text-faint" />{@label || @current}
      </button>
      <ul
        class="q-rowmenu-list q-listmenu-list menu menu-sm dropdown-content"
        role="menu"
        aria-label={gettext("Sort")}
        popover="manual"
        phx-mounted={JS.ignore_attributes(["style"])}
      >
        {render_slot(@inner_block)}
      </ul>
    </div>
    """
  end

  @doc """
  The filters in force, under a list's bar: each a token that says what it keeps and a
  link that takes it away, and "Clear" for them all. Nothing when none is on.
  """
  attr :id, :string, required: true
  attr :clear, :string, default: nil, doc: "the path with no filter on"

  slot :token do
    attr :id, :string
    attr :patch, :any, required: true, doc: "nil for a token that cannot be taken away"
    attr :label, :string, required: true, doc: "what taking it away says, for a screen reader"
    attr :class, :string
  end

  slot :inner_block, doc: "after the tokens: how many the filters keep, say"

  def filter_tokens(assigns) do
    ~H"""
    <div :if={@token != []} id={@id} class="q-tokens">
      <span :for={token <- @token} id={token[:id]} class={["q-tok", token[:class]]}>
        {render_slot(token)}
        <.link :if={token.patch} patch={token.patch} aria-label={token.label} class="q-tok-x">
          <.icon name="hero-x-mark-micro" class="size-3.5" />
        </.link>
      </span>
      <.link :if={@clear} id={"#{@id}-clear"} patch={@clear} class="q-tok-clear">
        {gettext("Clear")}
      </.link>
      {render_slot(@inner_block)}
    </div>
    """
  end
end

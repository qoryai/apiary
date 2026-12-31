defmodule ApiaryWeb.PageComponents do
  @moduledoc """
  The patterns every page of the console is built from, inside the frame
  (`ApiaryWeb.Layouts.app/1`). They are structure, not new looks: each draws with the
  tokens and classes the console already has.

  - `page_tabs/1`: a thing's tabs (a target, a node, a run): links, Overview first and
    Settings last, set apart at the bar's right end.
  - `settings_page/1`: a page of a level's settings, its section the `<h1>`; the frame names
    the level and lists its sections as the second column (`ApiaryWeb.Layouts.app/1`'s
    `sections` and `section`).
  - `page_form/1` and `page_form_foot/1`: a create or edit form as a separate page, never
    a dialog, with Cancel back to where it was opened from.
  - `not_on_runs/1`: the one plain line a page over secrets, variables or integrations says
    of what a run receives.
  - `context_column/1`: a form with its context, headed "About" and the page's topic, in a
    column beside it.

  A page's header is the shared look's, `page_header/1` of `QoryUI.Page`. Two more
  patterns are `ApiaryWeb.CoreComponents`': the confirmation in place, never a
  dialog (`inline_confirm/1`, and a deletion's, `ApiaryWeb.SettingsComponents.deletion_confirm/1`),
  and the empty state (`empty_state/1`).
  """
  use Phoenix.Component
  use Gettext, backend: ApiaryWeb.Gettext

  import QoryUI.Core, only: [icon: 1]
  import QoryUI.Page, only: [context_column: 1]

  alias ApiaryWeb.Format

  @doc """
  page_tabs/1 is a thing's tabs, under its header: a target's, a node's or a run's. Links,
  not an ARIA tablist: each tab is an address, a `patch` within the page's LiveView or a
  `navigate` to another's. The tab whose `key` is `current` is the page's. Settings, where
  the thing has settings, is the last tab (`settings`), set apart at the bar's right end;
  its few sections are listed in the page, never as a second column. Each tab's id is the
  bar's, then its key: `target-tabs-policy`.

      <.page_tabs id="node-tabs" label={gettext("Machine")} current={:overview}>
        <:tab key={:overview} patch={overview}>{gettext("Overview")}</:tab>
        <:tab key={:settings} patch={settings} settings>{gettext("Settings")}</:tab>
      </.page_tabs>

  A thing's bar sticks under the top bar and scrolls sideways. The tabs of a settings
  section (`place="section"`, Secrets | Variables, named by the section's title) stay in
  the page's flow under its `<h1>`, and wrap instead of scrolling.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the bar's name: the kind of thing, as Target"
  attr :current, :any, required: true, doc: "the key of the page's tab, an atom or a stage's id"

  attr :place, :string,
    default: "thing",
    values: ~w(thing section),
    doc:
      "a thing's tabs (sticky, scrolling sideways), or a settings section's (in the flow, wrapping)"

  slot :tab, required: true do
    attr :key, :any, required: true
    attr :patch, :string
    attr :navigate, :string
    attr :icon, :string
    attr :count, :any, doc: "a number beside the words, or its words (\"3 denied\")"
    attr :tone, :string, doc: "error: the number in red, as denials are"
    attr :settings, :boolean, doc: "the thing's Settings, the last tab"
  end

  def page_tabs(assigns) do
    assigns
    |> assign(:tab, Enum.map(assigns.tab, &written_count/1))
    |> QoryUI.Page.page_tabs()
  end

  # A whole number as the reader writes it.
  defp written_count(%{count: count} = tab) when is_integer(count),
    do: %{tab | count: Format.number(count)}

  defp written_count(tab), do: tab

  @doc """
  settings_page/1 is a page of a level's settings. The frame names the level (the second
  column's heading, the breadcrumb's level segment and the browser title) and lists its
  sections as the second column: the page passes them to `ApiaryWeb.Layouts.app/1` as
  `sections` (`ApiaryWeb.SettingsComponents.sections/2`, read when it mounts) and its
  section's key as `section`; a person's pages and the Instance's pass none, the frame has theirs.

  The page: the section's title, the page's one `<h1>` (`#settings-section-title`), one
  sentence of what it is for and its actions, above its content; its parts are `<h2>`s
  (`ApiaryWeb.SettingsComponents.part/1`). A section of forms keeps a 720 px column
  (`measure="read"`); a list, a 960 px one (`measure="list"`).
  The `context` slot, why the section exists, is a column beside the 720 px one, under it
  on a narrow page (`context_column/1`).

      <Layouts.app flash={@flash} current_scope={@current_scope} nav={:settings}
        sections={@sections} section={:runs} counts={@nav_counts}>
        <.settings_page section={:runs} title={gettext("Runs")}>
          <:subtitle>{gettext("How long this workspace keeps its runs.")}</:subtitle>
          ...
        </.settings_page>
      </Layouts.app>

  Where the h1 holds more than words, such as an integration's mark beside its name, the
  page gives that markup as `title_block`, and the h1 shows it in place of `title`; the
  h1, its id and its classes stay the same. `title` is still required and is still the
  plain words. The browser title is not read from the h1 or from this component: the
  page's LiveView sets it as `page_title`, from the same plain words
  (`ApiaryWeb.SettingsComponents.page_title/3`), as it gives the frame's crumbs.

      <.settings_page section={:integrations} title={@name} measure="list">
        <:title_block>
          <.icon name="hero-puzzle-piece-micro" class="size-4" />{@name}
        </:title_block>
        ...
      </.settings_page>
  """
  attr :heading, :string,
    default: nil,
    doc:
      "ignored: the frame names the level, and the section's title is the h1. Kept so a caller that passes it still compiles"

  attr :section, :atom, required: true, doc: "the section's key, as the second column has it"

  attr :title, :string,
    required: true,
    doc:
      "the section's title as plain words: the page's h1 where `title_block` is not given. A page that gives `title_block` still passes it, and sets its `page_title` from the same words"

  attr :measure, :string, default: "read", values: ~w(read list)

  slot :title_block,
    doc:
      "the h1's content in place of `title`, where it holds more than words (a mark beside the name). It does not reach the browser title, which the page sets from `title`'s words"

  slot :subtitle, doc: "one sentence: what the section is for"
  slot :actions, doc: "at most one primary and one default action"

  slot :context,
    doc: "why the section exists and what it changes, in a column beside it (`context_column/1`)" do
    attr :about, :string,
      required: true,
      doc: "the column's heading: About and the page's topic, such as \"About models\""
  end

  slot :inner_block, required: true

  def settings_page(assigns) do
    ~H"""
    <div class="q-settings q-settings-solo">
      <section
        id={"settings-section-#{@section}"}
        class={[
          "q-settings-main",
          "q-settings-main-#{@measure}",
          @context != [] && "q-settings-main-context"
        ]}
      >
        <header class="q-settings-head">
          <div class="min-w-0">
            <h1 id="settings-section-title" class="q-settings-title outline-none" tabindex="-1">
              {if @title_block == [], do: @title, else: render_slot(@title_block)}
            </h1>
            <p :if={@subtitle != []} class="q-settings-head-sub">{render_slot(@subtitle)}</p>
          </div>
          <div :if={@actions != []} class="q-settings-actions">{render_slot(@actions)}</div>
        </header>
        <%= if @context == [] do %>
          {render_slot(@inner_block)}
        <% else %>
          <.context_column>
            {render_slot(@inner_block)}
            <:context :for={context <- @context} about={context.about}>
              {render_slot(context)}
            </:context>
          </.context_column>
        <% end %>
      </section>
    </div>
    """
  end

  @doc """
  not_on_runs/1 is the one plain line a page over a workspace's secrets, variables or
  integrations says, once, near its top. The page gives its words (`inner_block`),
  saying what a run receives: the Secrets tab, with the `factory` feature, that a run
  receives these secrets when it starts; the integration pages, "A run receives only its security policy."; the
  Variables tab, that a run receives its variables when it starts.
  """
  attr :id, :string, default: "not-on-runs"
  attr :class, :any, default: nil

  slot :inner_block,
    required: true,
    doc: "the page's sentence, saying what a run receives"

  def not_on_runs(assigns) do
    ~H"""
    <p id={@id} class={["q-not-on-runs", @class]}>
      <.icon name="hero-information-circle-micro" class="q-not-on-runs-i size-4" />
      <span>{render_slot(@inner_block)}</span>
    </p>
    """
  end
end

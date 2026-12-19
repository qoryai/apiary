defmodule ApiaryWeb.PageComponents do
  @moduledoc """
  The patterns every page of the console is built from, inside the frame
  (`ApiaryWeb.Layouts.app/1`). They are structure, not new looks: each draws with the
  tokens and classes the console already has.

  - `page_header/1`: a page's title, its one-line description and its actions.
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

  Two more patterns are `ApiaryWeb.CoreComponents`': the confirmation in place, never a
  dialog (`inline_confirm/1`, and a deletion's, `ApiaryWeb.SettingsComponents.deletion_confirm/1`),
  and the empty state (`empty_state/1`).
  """
  use Phoenix.Component
  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.CoreComponents, only: [icon: 1]

  alias ApiaryWeb.Format
  alias ApiaryWeb.SettingsComponents

  @doc """
  page_header/1 is a page's header: its title, the page's one `<h1>`; one line under it of
  what the page is for (`description`); and at the right at most one primary and one
  default action (`actions`), or, where the page makes two peer kinds, two default
  actions and no primary, as on Machines; under the title on a phone. Beside the title, a
  state or a tag (`badge`); under the description, what the page says of itself before
  its content, such as the line of a narrowed list (`inner_block`).

      <.page_header title={gettext("Machines")}>
        <:description>{gettext("The machines and pools your runs run on.")}</:description>
        <:actions>
          <.button patch={new_node_path}>{gettext("New machine")}</.button>
          <.button patch={new_pool_path}>{gettext("New pool")}</.button>
        </:actions>
      </.page_header>
  """
  attr :id, :string, default: "page-header"
  attr :title, :string, required: true
  attr :class, :any, default: nil
  slot :badge, doc: "beside the title: a state or a tag"
  slot :description, doc: "one line: what the page is for"
  slot :actions, doc: "at most one primary and one default action"
  slot :inner_block, doc: "under the description, before the page's content"

  def page_header(assigns) do
    ~H"""
    <header id={@id} class={["q-page-head", @class]}>
      <div class="q-page-head-main">
        <div class="q-page-head-title">
          <h1 id={"#{@id}-title"} class="q-page-h1 outline-none" tabindex="-1">{@title}</h1>
          {render_slot(@badge)}
        </div>
        <p :if={@description != []} id={"#{@id}-description"} class="q-page-desc">
          {render_slot(@description)}
        </p>
        {render_slot(@inner_block)}
      </div>
      <div :if={@actions != []} id={"#{@id}-actions"} class="q-page-actions">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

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
    ~H"""
    <nav id={@id} class={["q-tabs", @place == "section" && "q-tabs-section"]} aria-label={@label}>
      <.link
        :for={tab <- @tab}
        id={"#{@id}-#{tab.key}"}
        patch={tab[:patch]}
        navigate={tab[:navigate]}
        aria-current={tab.key == @current && "page"}
        class={tab[:settings] && "q-tabs-end"}
      >
        <.icon :if={tab[:icon]} name={tab[:icon]} class="size-4" />
        {render_slot(tab)}
        <span :if={tab[:count]} class={["q-tabs-n", tab[:tone] == "error" && "q-tabs-bad"]}>
          {if is_integer(tab[:count]), do: Format.number(tab[:count]), else: tab[:count]}
        </span>
      </.link>
    </nav>
    """
  end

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
  context_column/1 is a form with its context: why the page exists and what it changes,
  and the steps the reader takes outside it, never a field, an option or a button the form
  shows. The context is an `<aside>` headed by the context's `about`, "About" and the
  page's topic, such as "About models", after the form in reading order. It stands
  beside the form where the page has 840 px for both, and under the form below that, so
  a settings page beside the sidebar and the second column shows it beside from a
  1366 px screen (`docs/ui.md`, Settings). A settings page passes its `context` slot
  (`settings_page/1`, `ApiaryWeb.SettingsComponents.layout/1`), which renders this.

      <.settings_page section={:model} title={gettext("Model")}>
        <.form ... novalidate>...</.form>
        <:context about={gettext("About models")}>
          <p>{gettext("Main's default model. ...")}</p>
        </:context>
      </.settings_page>
  """
  attr :id, :string, default: "page-context"
  slot :inner_block, required: true, doc: "the form, and what the page shows with it"

  slot :context, required: true, doc: "the column's paragraphs and lists" do
    attr :about, :string,
      required: true,
      doc: "the column's heading: About and the page's topic, such as \"About models\""
  end

  def context_column(assigns) do
    ~H"""
    <div class="q-context-grid">
      <div class="q-context-main">{render_slot(@inner_block)}</div>
      <aside id={@id} class="q-context" aria-labelledby={"#{@id}-h"}>
        <h2 id={"#{@id}-h"} class="q-context-h">{hd(@context).about}</h2>
        {render_slot(@context)}
      </aside>
    </div>
    """
  end

  @doc """
  page_form/1 is a form that creates or changes one thing, as a separate page: never a
  dialog over a list. Its title, one line of what it does, then the form in a 720 px
  column. The page's form holds its fields and ends with `page_form_foot/1`, its button
  and Cancel, which leads back to where the form was opened from: the list, or the
  thing's page. The breadcrumb adds the form's name as the page's last segment
  (`ApiaryWeb.Layouts.app/1`'s `crumb`), after the segments that lead back. There is no
  other way back in the header: a link the page adds names where it goes ("Back to the
  variables"), never a bare Back.

      <.page_form id="new-node" title={gettext("New machine")} cancel={nodes}>
        <:description>{gettext("A machine that runs runs.")}</:description>
        <.form for={@form} id="new-node-form" phx-submit="create" novalidate>
          <.input field={@form[:name]} label={gettext("Name")} />
          <.page_form_foot id="new-node-save" cancel={nodes}>
            <.button variant="primary" type="submit">{gettext("Create node")}</.button>
          </.page_form_foot>
        </.form>
      </.page_form>
  """
  attr :id, :string, required: true
  attr :title, :string, required: true

  attr :cancel, :string,
    default: nil,
    doc:
      "where the form was opened from; the header no longer leads there (the foot's Cancel, `page_form_foot/1`, and the breadcrumb do), kept so a caller that passes it still compiles"

  attr :cancel_by, :string,
    default: "navigate",
    values: ~w(navigate patch),
    doc: "kept with `cancel`"

  slot :description, doc: "one line: what the form does"
  slot :inner_block, required: true, doc: "the form"

  def page_form(assigns) do
    ~H"""
    <section id={@id} class="q-form-page" aria-labelledby={"#{@id}-title"}>
      <header class="q-page-head">
        <div class="q-page-head-main">
          <h1 id={"#{@id}-title"} class="q-page-h1 outline-none" tabindex="-1">{@title}</h1>
          <p :if={@description != []} class="q-page-desc">{render_slot(@description)}</p>
        </div>
      </header>
      <div class="q-form-page-body">
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  @doc """
  page_form_foot/1 is the foot of a form page's form: its button, then Cancel back to
  where the form was opened from (`cancel`), and one muted line beside them where the form
  needs one (`note`): who may change it, or what happens once it is saved. It is
  `ApiaryWeb.SettingsComponents.save/1`, the settings' foot.
  """
  attr :id, :string, default: nil
  attr :cancel, :string, required: true
  attr :cancel_by, :string, default: "navigate", values: ~w(navigate patch href)
  slot :inner_block, required: true, doc: "the button"
  slot :note, doc: "the muted line"

  def page_form_foot(assigns) do
    ~H"""
    <SettingsComponents.save id={@id} cancel={@cancel} cancel_by={@cancel_by}>
      {render_slot(@inner_block)}
      <:note :if={@note != []}>{render_slot(@note)}</:note>
    </SettingsComponents.save>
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

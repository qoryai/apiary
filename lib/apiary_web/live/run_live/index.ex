defmodule ApiaryWeb.RunLive.Index do
  @moduledoc """
  The runs of the workspace, the record: one flat list, newest first unless the reader
  sorts it otherwise, one line per run with its state, the workflow it ran, its work item,
  how it started, where and for how long, and its denials (`Apiary.Runs.list_facts/2`,
  `ApiaryWeb.RunComponents.runs_table/1`). It is narrowed as every list is (docs/ui.md,
  Lists): the views as tabs (every run, alive, ended badly, with denials, each counted
  under the other filters), one query field whose filters show as tokens, one Filter menu
  (target, state, runtime, host, machine or pool, workflow, work item, when it started,
  denials),
  and Sort (newest, oldest, longest, most denials). From 1280 px a rail beside the list
  holds the targets with their runs, pinned first, where a run under the other filters has
  a target; choosing one is the target filter. The Target column too shows only where a
  run of the page has a target. The query's `item:` (a work item's number) keeps the runs
  of that work item. The list has no time range until the
  reader sets one. Pages of 25, 50 or 100, "1–50 of 3,137", and Jump to date. The query's
  `machine:` (a machine's or a pool's public id, or the name of one in use; `node:`, its
  older word, still reads) keeps its runs, which its page links to; where the workspace
  has machines or pools, a Machine or pool column joins from 1300 px.

  Every filter, the order, the page size and the page are query parameters, read through
  `Apiary.Runs.Filters`: a value it does not know is dropped and the URL rewritten. What the
  reader types in the query field is read by `Apiary.Runs.Filters.apply_query/3` into the
  same parameters, the free text as `q`.

  Narrowed to one target, the list says so under its title, "Showing the runs of acme/shop
  only.", with the target's page, its Network access, its policy and "Show all runs",
  which takes the target away and keeps the rest; narrowed to a node, the same line names
  the node, with no Network access. The narrowing lives in the address alone, the target
  by its id (`?target=tg_…`): the page gives the frame its target
  (`ApiaryWeb.Narrowing.carried/2`), so the sidebar's Runs and Network access carry it,
  and nothing else does. What the address names is read with it (`ApiaryWeb.Narrowing`),
  so all of this is right from the first render, and an id that names no target of the
  workspace is dropped. The targets of one path on two systems, named together, are the
  path on both systems: the line says so, "Showing acme/shop only, on code.example and
  git.example.", each system a link to the runs of its target. The rail, the Filter menu
  and a typed `repo:` name a target as the line does, its system only where its path is
  shared, and write its id.

  From 1920 px a preview pane beside the list shows the run chosen (`?run=`, the run's
  number, patched by a click or ↑ and ↓ while the list has focus; the first row until
  then; a `?run=` with the run's `rn_` id is patched to its number): its state, its
  facts, its denials and the last lines of its log. The page learns the width from the
  `RunList` hook; below 1920 px a row is a link to the run's page.

  Live through the workspace's topic (`docs/ui.md`). A run on the page changes in place,
  by its DOM id; changes are collected and applied at most every 250 ms, and the rows are
  a keyed comprehension, so only the rows that changed are sent. A new run that the
  filters return is never inserted under the reader: the pill beside the title counts it,
  said politely to a screen reader, and the page asks again when the reader follows it.
  Whether a running run has gone quiet is decided here, on a 5 s timer and on every change,
  never in the browser.

  The page is loaded off the socket's process (`start_async`): the first render is the
  table's skeleton, later ones keep what is on screen until the new page arrives. The runs
  are the record (`observability`).
  """
  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :observability
  on_mount {ApiaryWeb.Access, :"run.read"}

  alias Apiary.Access
  alias Apiary.Nodes
  alias Apiary.Runs
  alias Apiary.Runs.Filters
  alias Apiary.Runs.{Record, Run}
  alias ApiaryWeb.MemberComponents
  alias ApiaryWeb.Narrowing
  alias ApiaryWeb.PreparationComponents
  alias ApiaryWeb.RunLive.Ending
  alias ApiaryWeb.TranscriptComponents

  @quiet_tick 5_000
  @summary_window 1_000
  @preview_window 1_000
  @flush_window 250
  @preview_lines 30
  @preview_denials 5

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:runs}
      width="work"
      narrowed={shown_carried(Narrowing.carried(@narrowing, @filters.target))}
    >
      <:crumb>{gettext("Runs")}</:crumb>

      <div id="runs-page" class={["q-lp", @preview_on && "q-lp-preview"]}>
        <.page_header title={gettext("Runs")}>
          <:description>
            {gettext(
              "Every run in this workspace, with its workflow, its work item and how it started."
            )}
          </:description>
          <.narrowed_line
            :if={narrowed_to(@filters, @narrowing)}
            scope={@current_scope}
            filters={@filters}
            narrowing={@narrowing}
            node={@narrowed_node}
            security={@security}
          />
          <:actions>
            <%!-- Never followed for the reader: a screen reader's cursor leaves focus on the
            body, which looks like "nothing focused". The pill is shown and said politely. --%>
            <span id="runs-new-status" role="status" aria-live="polite">
              <button
                :if={MapSet.size(@new_ids) > 0}
                id="runs-new"
                type="button"
                class="q-newpill q-newpill-show q-newpill-head"
                phx-click="show_new"
              >
                <.icon name="hero-arrow-up-micro" class="size-4" />
                {ngettext("%{number} new run", "%{number} new runs", MapSet.size(@new_ids),
                  number: Format.number(MapSet.size(@new_ids))
                )}
              </button>
            </span>
          </:actions>
        </.page_header>

        <.notice :if={@load_error} kind={:error} class="max-w-[80ch]">
          <span id="runs-error">
            {gettext(
              "The runs could not be loaded. Reload the page; if it keeps happening, Qory Apiary's log has the reason."
            )}
          </span>
        </.notice>

        <.notice :if={@dropped != [] or @refused != []} kind={:warning} class="max-w-[80ch]">
          <span id="runs-dropped">{dropped_sentence(@dropped, @refused)}</span>
        </.notice>

        <%= if !@load_error && !first_run?(@listing, @filters) do %>
          <.views id="runs-views" label={gettext("Views")}>
            <:view
              :for={view <- view_list(@filters)}
              id={"runs-view-#{view.key}"}
              patch={page_path(@current_scope, view.filters)}
              current={view.current}
              count={@views && Format.number(Map.fetch!(@views, view.count))}
            >
              {view.label}
            </:view>
          </.views>

          <div id="runs-filters" class="q-bar">
            <.list_search
              id="runs-query"
              class="q-find-query"
              label={gettext("Filter runs")}
              placeholder={gettext("Filter runs, e.g. state:failed item:3 started:>2026-10-01")}
              value={@filters.q}
              change="query"
              live={false}
            />
            <.filter_menu id="runs-filter" count={length(Filters.tokens(@filters))}>
              <:section
                key="target"
                label={gettext("Target")}
                icon="hero-folder"
                qualifier={pgettext("qualifier", "target")}
                value={shown(Narrowing.text(@narrowing, @filters.target))}
                rail
              >
                <.filter_options
                  id="filter-target"
                  name="target"
                  label={gettext("Target")}
                  values={List.wrap(Filters.target_value(@filters.target))}
                  options={
                    with_chosen(
                      target_options(@facets, @shared),
                      Filters.target_value(@filters.target),
                      Narrowing.text(@narrowing, @filters.target)
                    )
                  }
                  total={facet_total(@facets, :target)}
                  query={@narrow["target"]}
                  more="more_options"
                />
              </:section>
              <:section
                key="state"
                label={gettext("State")}
                icon="hero-check-circle"
                qualifier="state"
                value={
                  @filters.states != [] &&
                    (family_words(@filters.states) || state_words(@filters.states))
                }
              >
                <.filter_options
                  id="filter-state"
                  name="state"
                  label={gettext("State")}
                  multiple
                  values={@filters.states}
                  options={state_options(@facets, @narrow["state"], @filters.states)}
                  groups={state_groups(state_options(@facets, @narrow["state"], @filters.states))}
                  query={@narrow["state"]}
                />
              </:section>
              <:section
                :for={{name, label, icon} <- text_sections()}
                key={name}
                label={label}
                icon={icon}
                qualifier={qualifier(String.to_existing_atom(name))}
                value={shown(text_param(@filters, name))}
              >
                <.filter_options
                  id={"filter-#{name}"}
                  name={name}
                  label={label}
                  values={List.wrap(text_param(@filters, name))}
                  options={
                    @facets
                    |> facet_options(String.to_existing_atom(name))
                    |> with_chosen(text_param(@filters, name), text_param(@filters, name))
                    |> shown_options(name)
                  }
                  total={facet_total(@facets, String.to_existing_atom(name))}
                  query={@narrow[name]}
                  more="more_options"
                />
              </:section>
              <:section
                key="since"
                label={gettext("Started")}
                icon="hero-calendar"
                qualifier="started"
                value={Filters.range_label(@filters)}
              >
                <.filter_options
                  id="filter-since"
                  name="since"
                  label={gettext("Started")}
                  values={List.wrap(range_value(@filters))}
                  options={for {label, value} <- Filters.ranges(), do: {label, value, nil}}
                  dates={
                    %{
                      from: @filters.from && Date.to_iso8601(@filters.from),
                      to: @filters.to && Date.to_iso8601(@filters.to)
                    }
                  }
                />
              </:section>
              <:section
                key="denials"
                label={gettext("Denials")}
                icon="hero-no-symbol-micro"
                qualifier="denied"
                value={@filters.denials && gettext("With denials")}
              >
                <.filter_check
                  id="filter-denials"
                  name="denials"
                  label={gettext("With denials")}
                  checked={@filters.denials}
                />
              </:section>
            </.filter_menu>
            <.sort_menu
              id="runs-sort"
              current={sort_name(@filters.sort)}
              label={sort_label(@filters.sort)}
            >
              <.menu_item
                :for={sort <- Filters.sorts(:runs)}
                id={"runs-sort-#{sort}"}
                patch={page_path(@current_scope, Filters.put(@filters, sort: sort))}
                checked={@filters.sort == sort}
              >
                {sort_label(sort)}
              </.menu_item>
            </.sort_menu>
          </div>

          <.filter_tokens
            id="runs-tokens"
            clear={Filters.any?(@filters) && page_path(@current_scope, Filters.clear(@filters))}
          >
            <:token
              :for={token <- tokens(@current_scope, @filters, @narrowing)}
              id={token.id}
              class="q-tok-q"
              patch={token.remove}
              label={gettext("Remove %{token}", token: "#{token.qualifier}:#{token.value}")}
            >
              <span class="q-tok-k">{token.qualifier}:</span><span class="q-tok-v" title={token.value}><bdi>{token.value}</bdi></span>
            </:token>
          </.filter_tokens>

          <div class="q-with-rail">
            <.target_rail
              :if={rail_shown?(@rail, @filters)}
              id="runs-rail"
              label={gettext("Targets")}
              rail={@rail}
              chosen={Narrowing.chosen(@narrowing, @filters.target)}
              chosen_count={loaded_total(@loaded, @filters, @listing)}
              shared={@shared}
              query={@rail_query}
              path={&page_path(@current_scope, Filters.put(@filters, target: &1))}
            />

            <div class="q-with-preview">
              <div class="q-list-col">
                <%!-- Always there, so a screen reader hears what a view or a filter left. --%>
                <div id="runs-status" role="status" class="q-status">
                  <p
                    :if={@listing && @listing.runs != [] && Filters.any?(@filters)}
                    id="runs-summary"
                    class="q-matchline"
                  >
                    <.rich text={
                      rich_ngettext(
                        "%{number} run matches",
                        "%{number} runs match",
                        @listing.total,
                        number: {:b, Format.number(@listing.total)}
                      )
                    } />
                  </p>
                  <p :if={@listing && @listing.runs == []} class="sr-only">
                    {empty_title(@filters)}
                  </p>
                </div>

                <.runs_table
                  :if={@listing == nil || @listing.runs != []}
                  id="runs"
                  label={gettext("Runs")}
                  runs={(@listing && @listing.runs) || []}
                  scope={@current_scope}
                  quiet_ids={@quiet_ids}
                  selected={@preview_on && @preview_id}
                  loading={@listing == nil}
                  shared={@shared}
                  nodes={@nodes}
                  target={targets?(@listing, @facts)}
                  facts={@facts}
                  names={@names}
                  people={@people}
                  work_items={@work_items}
                  phx-hook="RunList"
                />

                <.empty_state
                  :if={@listing && @listing.runs == []}
                  icon={nil}
                  tone="neutral"
                  title={empty_title(@filters)}
                >
                  <span :if={@workspace_runs} id="runs-hidden">
                    {hidden_sentence(@workspace_runs)}
                  </span>
                  <:actions>
                    <.button
                      :if={last_token(@current_scope, @filters, @narrowing)}
                      id="runs-remove-last"
                      patch={last_token(@current_scope, @filters, @narrowing).remove}
                    >
                      {gettext("Remove %{token}",
                        token:
                          "#{last_token(@current_scope, @filters, @narrowing).qualifier}:#{last_token(@current_scope, @filters, @narrowing).value}"
                      )}
                    </.button>
                    <.button
                      :if={Filters.any?(@filters)}
                      id="runs-clear"
                      patch={page_path(@current_scope, Filters.clear(@filters))}
                    >
                      {gettext("Clear filters")}
                    </.button>
                  </:actions>
                </.empty_state>

                <.pager
                  :if={@listing && @listing.runs != []}
                  id="runs-pager"
                  prefix="runs"
                  first={(@listing.page - 1) * @listing.per + 1}
                  last={(@listing.page - 1) * @listing.per + length(@listing.runs)}
                  total={@listing.total}
                  previous={
                    @listing.page > 1 &&
                      page_path(@current_scope, %{@filters | page: @listing.page - 1})
                  }
                  next={
                    @listing.page < @listing.pages &&
                      page_path(@current_scope, %{@filters | page: @listing.page + 1})
                  }
                  previous_label={previous_label(@filters.sort)}
                  next_label={next_label(@filters.sort)}
                >
                  <.segments id="runs-per" label={gettext("Runs a page")}>
                    <:segment
                      :for={per <- Filters.pers()}
                      patch={page_path(@current_scope, Filters.put(@filters, per: per))}
                      pressed={@filters.per == per}
                    >
                      {Format.number(per)}
                    </:segment>
                  </.segments>
                  <div
                    :if={@filters.sort in ~w(newest oldest)}
                    id="runs-jump"
                    class="dropdown dropdown-top dropdown-end"
                    phx-hook="Menu"
                    phx-mounted={JS.ignore_attributes(["class"])}
                  >
                    <button
                      id="runs-jump-button"
                      type="button"
                      class="btn btn-ghost btn-sm"
                      aria-controls="runs-jump-panel"
                      aria-expanded="false"
                      phx-mounted={JS.ignore_attributes(["aria-expanded"])}
                    >
                      <.icon name="hero-calendar" class="size-4" />{gettext("Jump to date")}
                    </button>
                    <div
                      id="runs-jump-panel"
                      role="group"
                      aria-label={gettext("Jump to date")}
                      class="dropdown-content q-jumpdate"
                    >
                      <%!-- The page closes the menu once the day is one to go to; a day it
                           cannot go to is answered under the field. --%>
                      <form
                        id="runs-jump-form"
                        phx-change="jump_change"
                        phx-submit="jump"
                        novalidate
                      >
                        <label for="runs-jump-date">{gettext("Day")}</label>
                        <input
                          id="runs-jump-date"
                          type="date"
                          name="date"
                          class={["input input-sm", @jump_error && "input-error"]}
                          required
                          aria-invalid={@jump_error && "true"}
                          aria-describedby={@jump_error && "runs-jump-date-error"}
                        />
                        <.button type="submit" size="sm">{gettext("Go")}</.button>
                        <p
                          :if={@jump_error}
                          id="runs-jump-date-error"
                          class="col-span-full flex items-center gap-1.5 text-[12.5px]/[18px] text-error"
                        >
                          <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
                          {@jump_error}
                        </p>
                        <p class="q-jumpdate-note">
                          {if @filters.sort == "newest",
                            do: gettext("The page of the first run started on or before that day."),
                            else: gettext("The page of the first run started on or after that day.")}
                        </p>
                      </form>
                    </div>
                  </div>
                </.pager>
              </div>

              <.run_preview
                :if={@preview_on}
                id="runs-preview"
                scope={@current_scope}
                preview={@preview}
                shared={@shared}
              />
            </div>
          </div>
        <% end %>

        <div :if={!@load_error && first_run?(@listing, @filters)} class="grid gap-4">
          <.empty_state :if={!@listens} icon="hero-play-circle" title={gettext("No runs yet")}>
            {gettext("A run appears here when a machine or pool of this workspace starts one.")}
            <%= if @nodes_shown do %>
              {gettext("Add a machine, connect it, and start a run.")}
              <p :if={!@may_add_node}>{gettext("An owner or admin adds machines.")}</p>
            <% end %>
            <:actions :if={@may_add_node or @may_read_nodes}>
              <.button
                :if={@may_add_node}
                id="runs-new-node"
                variant="primary"
                navigate={
                  ~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/machines/new"
                }
              >
                {gettext("New machine")}
              </.button>
              <.button
                :if={!@may_add_node and @may_read_nodes}
                id="runs-go-to-nodes"
                navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/machines"}
              >
                {gettext("Go to Machines")}
              </.button>
            </:actions>
          </.empty_state>
          <.empty_state :if={@listens} icon="hero-play-circle" title={gettext("No runs yet")}>
            {gettext("No machine has posted a run to this workspace yet.")}
            <%= if @nodes_shown do %>
              {gettext("A machine posts once it is connected.")}
            <% end %>
            <:actions :if={@may_read_nodes}>
              <.button
                id="runs-go-to-nodes"
                navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/machines"}
              >
                {gettext("Go to Machines")}
              </.button>
            </:actions>
          </.empty_state>
          <.listening :if={@listens}>{gettext("Listening for the first run.")}</.listening>
        </div>
      </div>
    </Layouts.app>
    """
  end

  # The line of a list narrowed to one target or one node, under the title (the narrowing
  # ruling): what the list shows, the same target's Network access and its policy, and the
  # way back to every run, which takes away the target or the node and nothing else. What
  # the address names was read with it (`ApiaryWeb.Narrowing`), so the line is whole from
  # the first render. The names lead to their pages; a path that two targets share, given
  # alone, names each system instead, each a link to the runs of that system's target. A
  # node's line has no Network access: that list cannot be narrowed to a node. The links
  # beside the sentence are named by it for a screen reader; when "Show all runs" takes
  # the line away, focus goes to the page's title.
  attr :scope, :any, required: true
  attr :filters, Filters, required: true
  attr :narrowing, :map, default: nil, doc: "`ApiaryWeb.Narrowing.read/2` of the filters' target"
  attr :node, :map, default: nil, doc: "the node of the filters' `node`, as `node_of/2` read it"
  attr :security, :boolean, required: true

  defp narrowed_line(assigns) do
    %{scope: scope, filters: filters, narrowing: narrowing} = assigns

    assigns =
      case narrowed_to(filters, narrowing) do
        {:target, path} ->
          found = Narrowing.one(narrowing)
          system = Narrowing.shown_system(narrowing)

          assign(assigns,
            kind: :target,
            system: system,
            path: path,
            label: shown_target_label(system, path, true),
            shared_alone: Narrowing.shared_alone?(narrowing),
            page: found && ApiaryWeb.TargetComponents.target_path(scope, found),
            policy:
              found && assigns.security &&
                ApiaryWeb.TargetComponents.target_path(scope, found, ["policy"]),
            network:
              ~p"/#{scope.organisation}/#{scope.workspace}/network?#{Filters.target_params(filters.target)}",
            all: page_path(scope, Filters.put(filters, target: nil))
          )

        {:node, value} ->
          node = assigns.node && assigns.node.node

          assign(assigns,
            kind: :node,
            node_name: if(node, do: ApiaryWeb.NodeComponents.in_text(node), else: value),
            page:
              node && Access.can?(scope, :"node.read", node) &&
                ~p"/#{scope.organisation}/#{scope.workspace}/machines/#{node.public_id}",
            policy: nil,
            shared_alone: false,
            all: page_path(scope, Filters.put(filters, node: nil))
          )
      end

    # The sentence is given whole (no change tracking): a slot passed on through `rich/1`
    # is not drawn again when only a part of it changes.
    assigns =
      assign(assigns, :what, what(Map.delete(assigns, :__changed__)))

    ~H"""
    <p
      id="runs-narrowed"
      class="q-page-desc flex flex-wrap items-baseline gap-x-3 gap-y-0.5"
      phx-remove={Narrowing.focus_title("runs-narrowed")}
    >
      <span id="runs-narrowed-what">
        <.rich text={@what} />
      </span>
      <.link
        :if={@kind == :target}
        id="runs-narrowed-network"
        navigate={@network}
        class="q-link"
        aria-label={gettext("Network access, narrowed to %{name}", name: @label)}
      >
        {gettext("Network access")}
      </.link>
      <.link
        :if={@policy}
        id="runs-narrowed-policy"
        navigate={@policy}
        class="q-link"
        aria-describedby="runs-narrowed-what"
      >
        {gettext("Its policy")}
      </.link>
      <.link
        id="runs-narrowed-all"
        patch={@all}
        class="q-link"
        aria-describedby="runs-narrowed-what"
      >
        {gettext("Show all runs")}
      </.link>
    </p>
    """
  end

  # The sentence: the runs of one target or node, or of a path on several systems, each
  # a link to the runs of its own target.
  defp what(%{shared_alone: true} = assigns) do
    %{scope: scope, filters: filters} = assigns

    Narrowing.shared_sentence(
      assigns.narrowing,
      "runs-narrowed",
      &page_path(scope, Filters.put(filters, target: &1))
    )
  end

  defp what(assigns),
    do: rich_gettext("Showing the runs of %{name} only.", name: narrowed_name(assigns))

  defp narrowed_name(%{kind: :target, page: page} = assigns) when is_binary(page) do
    ~H"""
    <.link id="runs-narrowed-name" navigate={@page} class="q-link q-narrowed-name"><.target_name
      path={@path}
      system={@system}
    /></.link>
    """
  end

  defp narrowed_name(%{kind: :target} = assigns) do
    ~H"""
    <span id="runs-narrowed-name" class="q-narrowed-name"><.target_name
      path={@path}
      system={@system}
    /></span>
    """
  end

  defp narrowed_name(%{page: page} = assigns) when is_binary(page) do
    ~H"""
    <.link id="runs-narrowed-name" navigate={@page} class="q-link">{@node_name}</.link>
    """
  end

  defp narrowed_name(assigns) do
    ~H"""
    <span id="runs-narrowed-name">{@node_name}</span>
    """
  end

  # What the list is narrowed to, as its line names it: the targets of one path (`target=`
  # with their ids; never "none"), by that path, or a typed name that names no target, by
  # the text; else one node; a target goes first, and a node beside it stays a token.
  # Targets on different paths have no line: their token names them.
  defp narrowed_to(%Filters{target: [_ | _]} = filters, narrowing) do
    case Narrowing.path(narrowing) do
      nil -> narrowed_to(%{filters | target: nil}, nil)
      path -> {:target, path}
    end
  end

  defp narrowed_to(%Filters{target: {:name, name}}, _narrowing), do: {:target, name}
  defp narrowed_to(%Filters{node: node}, _narrowing) when is_binary(node), do: {:node, node}
  defp narrowed_to(%Filters{}, _narrowing), do: nil

  ## Lifecycle

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if connected?(socket) do
      Runs.subscribe(scope)
      # A run queued, or one that ends while it waits, changes the workspace's queue
      # (`Apiary.Dispatches.broadcast/1`): the queued runs are read again.
      Apiary.Dispatches.subscribe(scope.workspace.id)
      Process.send_after(self(), :quiet_tick, @quiet_tick)
    end

    {:ok,
     assign(socket,
       page_title: gettext("Runs"),
       filters: Filters.new(:runs),
       loaded: nil,
       listing: nil,
       views: nil,
       rail: nil,
       rail_query: nil,
       rail_limit: Runs.rail_size(),
       facets: %{},
       narrow: %{},
       limits: %{},
       shared: MapSet.new(),
       nodes: nil,
       facts: %{},
       names: %{},
       people: %{},
       workspace_runs: nil,
       new_ids: MapSet.new(),
       quiet_ids: MapSet.new(),
       loaded_at: DateTime.utc_now(),
       load_error: false,
       summary_window: :closed,
       preview_window: :closed,
       dropped: [],
       refused: [],
       chosen: nil,
       wide: false,
       preview_on: false,
       preview_id: nil,
       jump_error: nil,
       preview: nil,
       narrowing: nil,
       narrowed_node: nil
     )
     |> offers()
     |> ApiaryWeb.UserAuth.on_membership_change(&membership_changed/1)}
  end

  # What the page offers by what the reader may do, read again once their membership, or
  # what the edition shows them, changes (`ApiaryWeb.UserAuth.on_membership_change/2`).
  defp offers(socket) do
    scope = socket.assigns.current_scope
    nodes_shown = Apiary.Features.visible?(scope, :nodes)

    assign(socket,
      security: Access.can?(scope, :"security_policy.read", scope.workspace),
      # The empty list's words: a workspace with no node has the reader add one; one with
      # a node listens for the first run. A reader the nodes are hidden from adds none and
      # is told nothing of the workspace's nodes: theirs listens, whatever nodes it has.
      listens: not nodes_shown or has_nodes?(scope),
      # The node hints, where the nodes are shown to the reader.
      nodes_shown: nodes_shown,
      may_add_node: Access.can?(scope, :"node.create", scope.workspace),
      # The nodes' list, where the reader is shown it: an edition may hide the nodes.
      may_read_nodes: Access.can?(scope, :"node.read", scope.workspace),
      # A run's work item is a link to its page where the reader may read work items.
      work_items: Access.can?(scope, :"work_item.read", scope.workspace)
    )
  end

  # Whether the workspace has a node or a pool, as the reader may know it: a reader the
  # nodes are hidden from knows only the nodes the runs name (`Apiary.Runs.ran_on_a_node?/1`).
  defp has_nodes?(scope) do
    if Apiary.Features.visible?(scope, :nodes),
      do: Nodes.count_nodes(scope) |> Map.take([:node, :pool]) |> Map.values() |> Enum.sum() > 0,
      else: Runs.ran_on_a_node?(scope)
  end

  # The offers, and the node the address names, read for the reader as they are now: a
  # reader the nodes were hidden from meanwhile has no way to them left, and the node read
  # as such a reader reads it (`node_of/2`).
  defp membership_changed(socket) do
    socket = offers(socket)

    case socket.assigns.narrowed_node do
      %{for: node} -> assign(socket, :narrowed_node, node_of(socket.assigns.current_scope, node))
      nil -> socket
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {asked, rest} = Map.pop(params, "run")
    chosen = chosen_id(socket.assigns.current_scope, asked)
    filters = Filters.parse(rest, :runs)
    bad_run? = Map.has_key?(params, "run") and is_nil(chosen)

    # The targets the address names are read with it: an id that names none of the
    # workspace's is dropped like any value the page does not know.
    socket = narrow_target(socket, filters.target)
    filters = Narrowing.drop_unknown(filters, socket.assigns.narrowing)

    # The path's organisation and workspace are not filters.
    if not bad_run? and asked == chosen and
         Filters.to_params(filters) == Map.drop(rest, ["org", "workspace"]) do
      socket =
        socket
        |> keep_notices()
        |> assign(:chosen, chosen)
        |> narrow(filters)

      if socket.assigns.loaded && Filters.same?(filters, socket.assigns.filters),
        do: {:noreply, socket |> assign(:filters, filters) |> show_preview()},
        else: {:noreply, socket |> assign(:filters, filters) |> load()}
    else
      # A value the page does not know was dropped: the address bar says what is shown,
      # and the page says that the link was not read in full.
      {:noreply,
       socket
       |> assign(:dropped, filters.dropped ++ if(bad_run?, do: ["run"], else: []))
       |> put_private(:notice_kept, true)
       |> push_patch(
         to: page_path(socket.assigns.current_scope, %{filters | dropped: []}, chosen),
         replace: true
       )}
    end
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     push_patch(socket,
       to: page_path(socket.assigns.current_scope, Filters.change(socket.assigns.filters, params))
     )}
  end

  def handle_event("query", %{"q" => text}, socket) when is_binary(text) do
    scope = socket.assigns.current_scope

    {filters, refused} =
      Filters.apply_query(socket.assigns.filters, text, resolve: &Narrowing.typed(scope, &1))

    {:noreply,
     socket
     |> assign(:refused, refused)
     |> put_private(:notice_kept, refused != [])
     |> push_patch(to: page_path(scope, filters))}
  end

  def handle_event("query", _params, socket), do: {:noreply, socket}

  # What the reader types in a section narrows that section's options on the server, over
  # every value there is; Show more asks for more of them.
  def handle_event("narrow", %{"_filter" => name, "q" => q}, socket)
      when name in ~w(target state runtime host node workflow item) and is_binary(q) do
    narrow = Map.put(socket.assigns.narrow, name, String.slice(q, 0, 256))
    {:noreply, socket |> assign(:narrow, narrow) |> load_facets()}
  end

  def handle_event("narrow", _params, socket), do: {:noreply, socket}

  def handle_event("more_options", %{"name" => name}, socket)
      when name in ~w(target runtime host node workflow item) do
    limit = Map.get(socket.assigns.limits, name, Runs.facet_size()) + Runs.facet_size()

    {:noreply,
     socket |> assign(:limits, Map.put(socket.assigns.limits, name, limit)) |> load_facets()}
  end

  def handle_event("more_options", _params, socket), do: {:noreply, socket}

  def handle_event("rail_search", %{"q" => q}, socket) when is_binary(q) do
    query = q |> String.slice(0, 256) |> String.trim()

    {:noreply,
     socket
     |> assign(rail_query: if(query == "", do: nil, else: query), rail_limit: Runs.rail_size())
     |> load_rail()}
  end

  def handle_event("rail_search", _params, socket), do: {:noreply, socket}

  def handle_event("rail_more", _params, socket) do
    {:noreply, socket |> update(:rail_limit, &(&1 + Runs.rail_size())) |> load_rail()}
  end

  def handle_event("jump", %{"date" => date}, socket) when is_binary(date) do
    %{current_scope: scope, filters: filters} = socket.assigns

    case Date.from_iso8601(date) do
      {:ok, %Date{year: year} = day} when year in 2000..2999 ->
        page = Runs.jump_page(scope, filters, day)

        {:noreply,
         socket
         |> assign(:jump_error, nil)
         |> push_event("menu:close", %{id: "runs-jump"})
         |> push_patch(to: page_path(scope, %{filters | page: page}))}

      {:ok, _day} ->
        {:noreply,
         assign(socket, :jump_error, gettext("Choose a day from the year 2000 to 2999."))}

      # Empty, or a day not filled in to the end: the field sends nothing.
      _other ->
        {:noreply, assign(socket, :jump_error, gettext("Choose a day to jump to."))}
    end
  end

  def handle_event("jump_change", _params, socket),
    do: {:noreply, assign(socket, :jump_error, nil)}

  def handle_event("jump", _params, socket), do: {:noreply, socket}

  # The width the page is read at, from the RunList hook: the preview is for 1920 px and
  # more, and the first row is chosen there until the reader chooses one.
  def handle_event("viewport", %{"wide" => wide}, socket) when is_boolean(wide) do
    {:noreply, socket |> assign(:wide, wide) |> show_preview()}
  end

  def handle_event("viewport", _params, socket), do: {:noreply, socket}

  # A row chosen in the list, by a click or an arrow key: its id goes into the URL, so a
  # preview is a link. Only a run of the page is chosen here.
  def handle_event("select", %{"id" => id}, socket) when is_binary(id) do
    %{current_scope: scope, filters: filters, listing: listing} = socket.assigns

    if listing && Enum.any?(listing.runs, &(Integer.to_string(&1.number) == id)),
      do: {:noreply, push_patch(socket, to: page_path(scope, filters, id), replace: true)},
      else: {:noreply, socket}
  end

  def handle_event("select", _params, socket), do: {:noreply, socket}

  def handle_event("open", %{"id" => id}, socket) when is_binary(id) do
    %{current_scope: scope, listing: listing} = socket.assigns

    if listing && Enum.any?(listing.runs, &(Integer.to_string(&1.number) == id)),
      do:
        {:noreply,
         push_navigate(socket, to: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{id}")},
      else: {:noreply, socket}
  end

  def handle_event("open", _params, socket), do: {:noreply, socket}

  def handle_event("show_new", _params, socket) do
    filters = socket.assigns.filters

    if filters.page == 1,
      do: {:noreply, load(socket)},
      else:
        {:noreply,
         push_patch(socket, to: page_path(socket.assigns.current_scope, %{filters | page: 1}))}
  end

  @impl true
  def handle_async(:load, {:ok, %{filters: filters} = loaded}, socket) do
    if filters == socket.assigns.filters do
      {:noreply,
       socket
       |> assign(
         loaded: filters,
         listing: loaded.listing,
         views: loaded.views,
         rail: loaded.rail,
         facets: loaded.facets,
         shared: loaded.shared,
         nodes: loaded.nodes,
         facts: loaded.facts,
         names: loaded.names,
         people: loaded.people,
         workspace_runs: loaded.workspace_runs,
         loaded_at: loaded.at,
         new_ids: MapSet.new(),
         load_error: false
       )
       |> assign_quiet()
       |> show_preview()}
    else
      {:noreply, socket}
    end
  end

  def handle_async(:load, {:exit, _reason}, socket) do
    {:noreply, assign(socket, load_error: true)}
  end

  def handle_async(:facets, {:ok, %{filters: filters, key: key, facets: facets}}, socket) do
    if filters == socket.assigns.filters and key == facet_key(socket),
      do: {:noreply, assign(socket, :facets, facets)},
      else: {:noreply, socket}
  end

  def handle_async(:facets, {:exit, _reason}, socket), do: {:noreply, socket}

  def handle_async(:rail, {:ok, %{filters: filters, key: key, rail: rail}}, socket) do
    if filters == socket.assigns.filters and key == rail_key(socket),
      do: {:noreply, assign(socket, :rail, rail)},
      else: {:noreply, socket}
  end

  def handle_async(:rail, {:exit, _reason}, socket), do: {:noreply, socket}

  def handle_async(:views, {:ok, %{filters: filters, views: views}}, socket) do
    if filters == socket.assigns.filters,
      do: {:noreply, assign(socket, :views, views)},
      else: {:noreply, socket}
  end

  def handle_async(:views, {:exit, _reason}, socket), do: {:noreply, socket}

  def handle_async(:preview, {:ok, %{id: id, preview: preview}}, socket) do
    if id == socket.assigns.preview_id,
      do: {:noreply, assign(socket, :preview, preview)},
      else: {:noreply, socket}
  end

  def handle_async(:preview, {:exit, _reason}, socket), do: {:noreply, socket}

  # Changes are collected and applied at most once every @flush_window: at once for the
  # first, then together when the window ends. A busy workspace costs this page one render
  # and at most one query a window, however many batches land: the message carries the run.
  # Only the rows that were queued or are have their facts read again (`changed_facts/3`),
  # together, whatever their number.
  @impl true
  def handle_info({:run_changed, run}, socket), do: {:noreply, collect(socket, [run])}

  # The workspace's queue changed: the queued runs, and the runs of the page that were
  # queued when it was read, are read again, in one query, once a window however many
  # changes land in it (`read_queue/1`), and changed as any run.
  def handle_info({Apiary.Dispatches, :changed}, socket),
    do: {:noreply, socket |> put_private(:queue_changed, true) |> window()}

  def handle_info(:flush_runs, socket) do
    if map_size(socket.private[:changed] || %{}) > 0 or socket.private[:queue_changed] do
      Process.send_after(self(), :flush_runs, @flush_window)
      {:noreply, flush(socket)}
    else
      {:noreply, put_private(socket, :flush_window, :closed)}
    end
  end

  def handle_info(:quiet_tick, socket) do
    Process.send_after(self(), :quiet_tick, @quiet_tick)
    {:noreply, socket |> assign_quiet() |> assign_preview_quiet()}
  end

  def handle_info(:summary_window_over, socket) do
    case socket.assigns.summary_window do
      :dirty -> {:noreply, socket |> assign(:summary_window, :closed) |> touch_views()}
      _open -> {:noreply, assign(socket, :summary_window, :closed)}
    end
  end

  def handle_info(:preview_window_over, socket) do
    case socket.assigns.preview_window do
      :dirty -> {:noreply, socket |> assign(:preview_window, :closed) |> reload_preview()}
      _open -> {:noreply, assign(socket, :preview_window, :closed)}
    end
  end

  defp collect(socket, runs) do
    changed = Enum.reduce(runs, socket.private[:changed] || %{}, &Map.put(&2, &1.id, &1))
    socket |> put_private(:changed, changed) |> window()
  end

  # A change waits for the open window to end, or opens one and is applied at once.
  defp window(socket) do
    case socket.private[:flush_window] do
      :open ->
        socket

      _closed ->
        Process.send_after(self(), :flush_runs, @flush_window)
        socket |> put_private(:flush_window, :open) |> flush()
    end
  end

  # After a change of the workspace's queue, the queued runs and the runs of the page
  # that were queued when it was read, in one query, among the changed runs.
  defp read_queue(%{private: %{queue_changed: true}} = socket) do
    %{current_scope: scope, listing: listing} = socket.assigns
    on_page = for run <- listing.runs, Run.queued?(run), do: run.id
    runs = Runs.queued_or(scope, on_page)
    changed = Enum.reduce(runs, socket.private[:changed] || %{}, &Map.put(&2, &1.id, &1))
    socket |> put_private(:changed, changed) |> put_private(:queue_changed, false)
  end

  defp read_queue(socket), do: socket

  defp flush(%{assigns: %{listing: nil}} = socket),
    do: socket |> put_private(:changed, %{}) |> put_private(:queue_changed, false)

  defp flush(socket) do
    socket = read_queue(socket)

    %{listing: listing, filters: filters, current_scope: scope, new_ids: new_ids} =
      socket.assigns

    changed = socket.private[:changed] || %{}
    socket = put_private(socket, :changed, %{})
    on_page = MapSet.new(listing.runs, & &1.id)

    # Only a run that did not exist when the page was read can be new to it; an old run
    # of another page changing costs nothing. One query for all of them.
    candidates =
      for {id, run} <- changed,
          not MapSet.member?(on_page, id),
          not MapSet.member?(new_ids, id),
          DateTime.compare(run.inserted_at, socket.assigns.loaded_at) == :gt,
          do: id

    new = if candidates == [], do: [], else: Runs.matching_ids(scope, filters, candidates)

    socket =
      if Enum.any?(changed, fn {id, _run} -> MapSet.member?(on_page, id) end) do
        runs = Enum.map(listing.runs, &changed_row(Map.get(changed, &1.id), &1))
        facts = changed_facts(socket, listing.runs, changed)

        socket
        |> assign(
          listing: %{listing | runs: runs},
          facts: Map.merge(socket.assigns.facts, facts),
          people: Map.merge(socket.assigns.people, people_of(facts))
        )
        |> assign_quiet()
      else
        socket
      end

    socket = if new == [], do: socket, else: assign(socket, :new_ids, Enum.into(new, new_ids))

    socket =
      case socket.assigns.preview do
        %{run: %{id: id}} when is_map_key(changed, id) -> touch_preview(socket)
        _other -> socket
      end

    if map_size(changed) > 0, do: touch_views(socket), else: socket
  end

  # The views' counts are counted again at once on the first change, then at most once a
  # second while changes keep coming. The rail is not: its rows would move under the
  # reader; it is read again with the list.
  defp touch_views(%{assigns: %{summary_window: :closed}} = socket) do
    %{current_scope: scope, filters: filters} = socket.assigns
    Process.send_after(self(), :summary_window_over, @summary_window)

    socket
    |> assign(:summary_window, :open)
    |> start_async(:views, fn -> %{filters: filters, views: Runs.view_counts(scope, filters)} end)
  end

  defp touch_views(socket), do: assign(socket, :summary_window, :dirty)

  defp touch_preview(%{assigns: %{preview_window: :closed}} = socket) do
    Process.send_after(self(), :preview_window_over, @preview_window)
    socket |> assign(:preview_window, :open) |> reload_preview()
  end

  defp touch_preview(socket), do: assign(socket, :preview_window, :dirty)

  defp load(socket) do
    %{current_scope: scope, filters: filters} = socket.assigns

    if connected?(socket) do
      facets_opts = [narrow: socket.assigns.narrow, limits: socket.assigns.limits]
      rail_opts = rail_opts(socket)

      # The task does not inherit the process's locale: what `Apiary.Runs` names in it
      # (a facet's option) is named in the workspace's domain all the same.
      start_async(socket, :load, fn ->
        ApiaryWeb.Lingo.with_locale(scope, fn ->
          now = DateTime.utc_now()
          listing = Runs.page_runs(scope, filters, now)
          # The workflow names, read once for the page's runs: their workflow and their kind.
          names = Apiary.Stages.workflow_names(scope.workspace)

          facts = facts_of(scope, listing.runs, names, now)

          %{
            filters: filters,
            at: now,
            listing: listing,
            views: Runs.view_counts(scope, filters, now),
            rail: Runs.target_counts(scope, filters, [now: now] ++ rail_opts),
            facets: Runs.run_facets(scope, filters, [now: now] ++ facets_opts),
            shared: Runs.shared_paths(scope),
            nodes: nodes_of(scope, listing.runs),
            facts: facts,
            names: names,
            people: people_of(facts),
            workspace_runs: if(listing.total == 0, do: Runs.count_runs(scope))
          }
        end)
      end)
    else
      socket
    end
  end

  # What the list shows beside the runs `runs`, by run id.
  defp facts_of(scope, runs, names, now),
    do: scope |> Runs.list_facts(runs, names) |> with_starts(scope, runs, now)

  # The facts of the page's changed runs that were queued or are: what a run waits for ends
  # or changes, and a member who takes it in place of a machine is how it started. The
  # facts of any other run stay as they were read.
  defp changed_facts(%{assigns: assigns}, runs, changed) do
    queued =
      for %{id: id} = run <- runs,
          new = changed[id],
          Run.queued?(run) or Run.queued?(new),
          do: new

    facts_of(assigns.current_scope, queued, assigns.names, DateTime.utc_now())
  end

  # A row's run as it changed, if it did. A run that stopped on a fault in Qory keeps
  # reading Stopped (`Apiary.Stages.StopCause.run_paused?/1`), read only for a run that
  # exited with `harness_invalid` or `model_key_unauthorized`.
  defp changed_row(nil, run), do: run

  defp changed_row(%Run{exit_reason: reason} = changed, _run)
       when reason in ~w(harness_invalid model_key_unauthorized),
       do: %{changed | qory_paused: Apiary.Stages.StopCause.run_paused?(changed)}

  defp changed_row(changed, _run), do: changed

  # Each queued run of the page that waits on its model keys has when it starts in its
  # facts (`starts`, `Apiary.Runs.Waiting.starts_all/3`), in plain words: "Starts at
  # 14:00". One that waits for variables has the line that asks for them, the target's
  # name a link to its Variables tab.
  defp with_starts(facts, scope, runs, now) do
    queued = Enum.filter(runs, &Run.queued?/1)

    starts =
      Apiary.Runs.Waiting.starts_all(Enum.map(queued, & &1.dispatch_run_id), now, scope.user)

    Enum.reduce(queued, facts, fn run, facts ->
      case starts_words(starts[run.dispatch_run_id], scope) do
        nil -> facts
        words -> Map.update(facts, run.id, %{starts: words}, &Map.put(&1, :starts, words))
      end
    end)
  end

  defp starts_words({:variables, _target, _names} = reason, scope),
    do: PreparationComponents.starts_words(reason, scope.organisation, scope.workspace)

  defp starts_words(reason, _scope) do
    case PreparationComponents.starts_words(reason, nil) do
      nil -> nil
      words -> ApiaryWeb.RichText.plain_text(words)
    end
  end

  # The people the page's runs name in how they started, by account id: one read.
  defp people_of(facts) do
    facts
    |> Map.values()
    |> Enum.flat_map(fn
      %{started_by: {kind, _attempt, _of, id}} when kind in [:answers, :comment] -> [id]
      %{started_by: {_kind, id}} -> List.wrap(id)
      _other -> []
    end)
    |> Enum.uniq()
    |> ApiaryWeb.People.accounts()
  end

  # The Target column is there where a run of the page has a target: the target of its
  # start, or else its work item's.
  defp targets?(nil, _facts), do: false

  defp targets?(%{runs: runs}, facts) do
    Enum.any?(runs, fn run ->
      is_binary(run.target_path) or
        match?(%{work_item: %{target_path: path}} when is_binary(path), facts[run.id])
    end)
  end

  # The rail is there where a run under the other filters has a target: its runs are not
  # all unassigned. A chosen target keeps it, so its All targets is there to clear it. Not
  # while it loads.
  defp rail_shown?(nil, _filters), do: false
  defp rail_shown?(_rail, %{target: target}) when target not in [nil, []], do: true
  defp rail_shown?(%{all: all, unassigned: unassigned}, _filters), do: all > unassigned

  # The nodes the page's runs ran on, for the Node column: none, and no column, for a
  # workspace that has no node and a page none of whose runs names one. A reader the nodes
  # are hidden from has the column where a run of the workspace names a node
  # (`has_nodes?/1`).
  defp nodes_of(scope, runs) do
    ids = for %{node_id: id} <- runs, id, uniq: true, do: id
    if ids != [] or has_nodes?(scope), do: Nodes.names(scope, ids)
  end

  # What the address narrows to, read with it, before the page renders: the targets its
  # `target` names (`ApiaryWeb.Narrowing`), and the node in use its `node` names, by its
  # public id or its name. Read again only when the address names others; a path the
  # read finds shared is shared for the page's names at once.
  defp narrow_target(socket, target) do
    case socket.assigns.narrowing do
      %{for: ^target} ->
        socket

      _other ->
        narrowing = Narrowing.read(socket.assigns.current_scope, target)

        socket
        |> assign(:narrowing, narrowing)
        |> update(:shared, &MapSet.union(&1, MapSet.new(Narrowing.shared_paths(narrowing))))
    end
  end

  defp narrow(socket, %Filters{target: target, node: node}) do
    socket = narrow_target(socket, target)

    case socket.assigns.narrowed_node do
      %{for: ^node} -> socket
      _other -> assign(socket, :narrowed_node, node_of(socket.assigns.current_scope, node))
    end
  end

  # A reader the nodes are hidden from has the node read only among the nodes the runs
  # name (`Apiary.Runs.run_node/2`), the names the list already shows them: any other is
  # read as a node that matches nothing.
  defp node_of(scope, value) when is_binary(value) do
    node =
      if Apiary.Features.visible?(scope, :nodes),
        do:
          Nodes.get_node(scope, value) ||
            Enum.find(Nodes.list_nodes(scope, %{q: value}), &(&1.name == value)),
        else: Runs.run_node(scope, value)

    %{for: value, node: node}
  end

  defp node_of(_scope, _value), do: nil

  defp load_facets(socket) do
    %{current_scope: scope, filters: filters, narrow: narrow, limits: limits} = socket.assigns
    key = facet_key(socket)

    start_async(socket, :facets, fn ->
      ApiaryWeb.Lingo.with_locale(scope, fn ->
        %{
          filters: filters,
          key: key,
          facets: Runs.run_facets(scope, filters, narrow: narrow, limits: limits)
        }
      end)
    end)
  end

  defp facet_key(socket), do: {socket.assigns.narrow, socket.assigns.limits}

  defp load_rail(socket) do
    %{current_scope: scope, filters: filters} = socket.assigns
    key = rail_key(socket)
    opts = rail_opts(socket)

    start_async(socket, :rail, fn ->
      %{filters: filters, key: key, rail: Runs.target_counts(scope, filters, opts)}
    end)
  end

  defp rail_key(socket), do: {socket.assigns.rail_query, socket.assigns.rail_limit}

  # The pinned targets are the sidebar's (`counts.pins`), in its order.
  defp rail_opts(socket) do
    pins = (socket.assigns[:nav_counts] || %{})[:pins] || []

    [
      narrow: socket.assigns.rail_query,
      limit: socket.assigns.rail_limit,
      pinned: Enum.filter(pins, &is_binary(&1[:public_id]))
    ]
  end

  ## The preview

  # Which run the preview shows: the one the URL chose, else the page's first; none below
  # 1920 px, where there is no pane to show it in.
  defp show_preview(socket) do
    %{wide: wide, chosen: chosen, listing: listing} = socket.assigns

    id =
      cond do
        not wide -> nil
        chosen -> chosen
        listing && listing.runs != [] -> Integer.to_string(hd(listing.runs).number)
        true -> nil
      end

    cond do
      is_nil(id) ->
        assign(socket, preview_on: false, preview_id: nil, preview: nil)

      id == socket.assigns.preview_id ->
        assign(socket, :preview_on, true)

      true ->
        socket
        |> assign(preview_on: true, preview_id: id, preview: nil)
        |> reload_preview()
    end
  end

  defp reload_preview(%{assigns: %{preview_id: nil}} = socket), do: socket

  defp reload_preview(socket) do
    %{current_scope: scope, preview_id: id, listing: listing} = socket.assigns
    on_page = listing && Enum.find(listing.runs, &(Integer.to_string(&1.number) == id))

    start_async(socket, :preview, fn ->
      # A row's run can be a moment behind the record: the preview reads it again.
      run =
        case on_page do
          %{} = run ->
            Record.reload(scope, run)

          nil ->
            case Record.fetch_run(scope, id) do
              {:ok, run} -> run
              :error -> nil
            end
        end

      run =
        run &&
          %{
            run
            | qory_paused: Apiary.Stages.StopCause.run_paused?(run),
              freed_by: if(Run.freed?(run), do: Apiary.Runs.Cancel.canceller(run))
          }

      %{id: id, preview: run && preview_of(scope, run)}
    end)
  end

  # The log's last lines are `run.read_log`'s, as the run page's Terminal tab is: for a
  # reader who may not, none is read, and the preview has no terminal. They are drawn as
  # that tab opens: the Transcript's last lines where it opens in the Transcript, else the
  # log's last lines as plain text.
  # The run of a member (`Apiary.Runs.Run.member?/1`) has no log: its preview has the facts
  # of its page.
  defp preview_of(scope, run) do
    member? = Run.member?(run)
    log? = not member? and Access.can?(scope, :"run.read_log", run)
    {transcript, results} = if log?, do: transcript_tail(scope, run), else: {[], true}

    denials =
      if run.denied_count > 0,
        do: Record.connections(scope, run, decision: "denied"),
        else: %{rows: [], total: 0}

    %{
      run: run,
      with: if(member?, do: MemberComponents.person(scope, run.member_id)),
      process: if(member?, do: Apiary.Processes.run_number(run.dispatch_run_id)),
      quiet: not is_nil(quiet_for(run)),
      log?: log?,
      transcript: transcript,
      results: results,
      lines:
        if(log? and transcript == [],
          do: Record.log_tail(scope, run, @preview_lines),
          else: []
        ),
      denials: Enum.take(denials.rows, @preview_denials),
      more_denials: max(denials.total - @preview_denials, 0)
    }
  end

  # The Transcript's last lines, read whole, and whether its results leave their text out
  # (`ApiaryWeb.TranscriptComponents.transcript/1`, `results`). None where the run page's
  # Terminal tab opens in Raw: a run with no Transcript, and a pseudo-terminal's run with a
  # log (`ApiaryWeb.RunPageComponents.terminal/1`).
  defp transcript_tail(scope, run) do
    index = Record.timeline(scope, run)
    light = index.items |> TranscriptComponents.lines(index.texts) |> Enum.take(-@preview_lines)
    results = index.texts > 0 or Enum.any?(index.items, &(&1.kind == :turn_finished))

    if light == [] or raw_first?(scope, run) do
      {[], results}
    else
      # The item the run ended on has its mark, as on the run page.
      ending = Ending.seq(scope, run, index)
      ended = for item <- light, Ending.of_item?(item, ending), do: item.seq

      items =
        for item <- Record.items(scope, run, light),
            do: Map.put(item, :ended_run, item.seq in ended)

      {items, results}
    end
  end

  defp raw_first?(scope, run) do
    log = Record.log_summary(scope, run)
    log.chunks > 0 and log.streams == ["terminal"]
  end

  defp assign_preview_quiet(%{assigns: %{preview: %{run: run} = preview}} = socket) do
    quiet = not is_nil(quiet_for(run))

    if quiet == preview.quiet,
      do: socket,
      else: assign(socket, :preview, %{preview | quiet: quiet})
  end

  defp assign_preview_quiet(socket), do: socket

  # Assigned only when the set changes: the seconds tick in the browser.
  defp assign_quiet(%{assigns: %{listing: nil}} = socket), do: socket

  defp assign_quiet(socket) do
    now = DateTime.utc_now()

    quiet =
      for run <- socket.assigns.listing.runs, quiet_for(run, now), into: MapSet.new(), do: run.id

    if quiet == socket.assigns.quiet_ids, do: socket, else: assign(socket, :quiet_ids, quiet)
  end

  ## Words and paths

  # A notice of a rewritten link or a refused word stays for the view it led to, and goes
  # with the reader's next change.
  defp keep_notices(socket) do
    if socket.private[:notice_kept],
      do: put_private(socket, :notice_kept, false),
      else: assign(socket, dropped: [], refused: [])
  end

  defp dropped_sentence(names, []) do
    pngettext(
      "plain",
      "The link's %{names} filter could not be read, so it is not applied.",
      "The link's %{names} filters could not be read, so they are not applied.",
      length(names),
      names: Enum.join(names, ", ")
    )
  end

  defp dropped_sentence(_names, words) do
    pngettext(
      "plain",
      "%{words} could not be read, so it is not applied.",
      "%{words} could not be read, so they are not applied.",
      length(words),
      words: Enum.join(words, " ")
    )
  end

  defp page_path(scope, %Filters{} = filters, run \\ nil) do
    params = Filters.to_params(filters)
    params = if run, do: Map.put(params, "run", run), else: params
    ~p"/#{scope.organisation}/#{scope.workspace}/runs?#{params}"
  end

  # How many runs the list holds under the filters on the page, once they are the ones the
  # listing was read for: the rail's count of a chosen target it misses.
  defp loaded_total(%Filters{} = loaded, filters, %{total: total}),
    do: if(Filters.same?(loaded, filters), do: total)

  defp loaded_total(_loaded, _filters, _listing), do: nil

  # The run `?run=` chooses, as the URL carries it: its number, as written. A run's
  # `public_id`, `rn_…`, is the number of that run of the workspace, so the address is
  # patched to it; nil for anything else, and for an `rn_` id the workspace has no run of.
  defp chosen_id(scope, value) do
    cond do
      Run.parse_number(value) != :error ->
        value

      Run.public_id?(value) ->
        case Apiary.Runs.get_run_by_param(scope, value) do
          %Run{number: number} -> Integer.to_string(number)
          nil -> nil
        end

      true ->
        nil
    end
  end

  # No run in the workspace at all, and nothing narrowing the view: the first-run states.
  defp first_run?(%{total: 0}, filters), do: not Filters.any?(filters)
  defp first_run?(_listing, _filters), do: false

  defp hidden_sentence(n) do
    ngettext("%{number} run is hidden by them.", "%{number} runs are hidden by them.", n,
      number: Format.number(n)
    )
  end

  # The views: every run, the alive ones, the ones that ended badly, the ones with
  # denials; each sets the states and the denials and keeps every other filter.
  defp view_list(filters) do
    alive = Filters.family_states("alive")
    badly = Filters.family_states("ended_badly")

    [
      %{key: "all", label: gettext("All"), count: :all, states: [], denials: false},
      %{key: "alive", label: gettext("Alive"), count: :alive, states: alive, denials: false},
      %{
        key: "ended-badly",
        label: gettext("Ended badly"),
        count: :ended_badly,
        states: badly,
        denials: false
      },
      %{
        key: "denials",
        label: gettext("With denials"),
        count: :with_denials,
        states: [],
        denials: true
      }
    ]
    |> Enum.map(fn view ->
      Map.merge(view, %{
        filters: Filters.put(filters, states: view.states, denials: view.denials),
        current: filters.states == view.states and filters.denials == view.denials
      })
    end)
    |> then(fn views ->
      # States that are no view's, or states and denials together, are narrowed from
      # every run: All is the view, and the tokens say the rest.
      if Enum.any?(views, & &1.current),
        do: views,
        else: List.update_at(views, 0, &%{&1 | current: true})
    end)
  end

  # The filters as tokens in the query field, less the ones the current view says.
  defp tokens(scope, filters, narrowing) do
    except =
      if filters.states != [] and Enum.any?(tl(view_list(filters)), & &1.current),
        do: [:state],
        else: []

    except = if filters.denials and filters.states == [], do: [:denied | except], else: except

    filters
    |> Filters.tokens(except: except, target_text: &Narrowing.text(narrowing, &1))
    |> Enum.map(fn token ->
      %{
        id: "runs-token-#{token.key}",
        qualifier: qualifier(token.key),
        value: shown(token.value),
        remove: page_path(scope, token.without)
      }
    end)
  end

  defp last_token(scope, filters, narrowing),
    do: scope |> tokens(filters, narrowing) |> List.last()

  defp qualifier(:target), do: pgettext("qualifier", "target")
  # The filter of a machine or a pool is typed `machine:`; `node:`, its older word, still
  # reads (`Apiary.Runs.Filters`).
  defp qualifier(:node), do: "machine"
  defp qualifier(:machine_type), do: "machine-type"
  defp qualifier(key), do: Atom.to_string(key)

  # The Target section's options in the one notation of a target: its system before its
  # path only where the path is on more than one system, as every page writes a target.
  # Each option's value is the target's id, which the address writes.
  defp target_options(facets, shared) do
    for {label, value, count} <- facet_options(facets, :target) do
      case label do
        {system, path} ->
          {if(MapSet.member?(shared, path), do: "#{system}/#{path}", else: path), value, count}

        label ->
          {label, value, count}
      end
    end
  end

  defp text_sections do
    [
      {"runtime", gettext("Runtime"), "hero-cpu-chip"},
      {"host", gettext("Host"), "hero-server-stack"},
      {"node", gettext("Machine or pool"), "hero-server"},
      {"workflow", gettext("Workflow"), "hero-queue-list"},
      {"item", gettext("Work item"), "hero-rectangle-stack"}
    ]
  end

  defp text_param(filters, "item"), do: filters.item && Integer.to_string(filters.item)
  defp text_param(filters, "runtime"), do: filters.runtime
  defp text_param(filters, "host"), do: filters.host
  defp text_param(filters, "node"), do: filters.node
  defp text_param(filters, "workflow"), do: filters.workflow

  defp sort_label("newest"), do: gettext("Newest")
  defp sort_label("oldest"), do: gettext("Oldest")
  defp sort_label("longest"), do: gettext("Longest")
  defp sort_label("denials"), do: gettext("Most denials")

  defp sort_name("newest"), do: gettext("newest first")
  defp sort_name("oldest"), do: gettext("oldest first")
  defp sort_name("longest"), do: gettext("longest first")
  defp sort_name("denials"), do: gettext("most denials first")

  defp previous_label("newest"), do: gettext("Newer")
  defp previous_label("oldest"), do: gettext("Older")
  defp previous_label(_sort), do: gettext("Previous")

  defp next_label("newest"), do: gettext("Older")
  defp next_label("oldest"), do: gettext("Newer")
  defp next_label(_sort), do: gettext("Next")

  # Every state, in its family's order, with its count under the other filters; a state no
  # run has shows without a count, so the section keeps its shape from one view to the next.
  # What the reader typed in the section (`narrow`) keeps the states whose word contains
  # it, in any case; a chosen state stays, so that a change of the boxes keeps it.
  defp state_options(facets, narrow, chosen) do
    counts =
      for {state, _value, count} <- facet_options(facets, :state), into: %{}, do: {state, count}

    typed = narrow |> to_string() |> String.trim() |> String.downcase()

    for family <- Filters.families(),
        state <- family.states,
        label = state_label(state),
        typed == "" or String.contains?(String.downcase(label), typed) or state in chosen,
        do: {label, state, counts[state]}
  end

  # The section's headings, each over the family's states among `options`: the family's
  # checkbox reads its label and is named for a screen reader as a sentence ("Every alive
  # state"). A family with none of `options` has no heading; with none at all, the section
  # says that nothing matches.
  defp state_groups(options) do
    shown = for {_label, state, _count} <- options, do: state

    for family <- Filters.families(), Enum.any?(family.states, &(&1 in shown)) do
      %{
        key: family.key,
        label: family.label,
        name: family_checkbox_name(family.key),
        states: family.states
      }
    end
  end

  defp family_checkbox_name("alive"), do: gettext("Every alive state")
  defp family_checkbox_name("ended_well"), do: gettext("Every state that ended well")
  defp family_checkbox_name("cancelled"), do: gettext("Every cancelled state")
  defp family_checkbox_name("paused"), do: gettext("Every stopped state")
  defp family_checkbox_name("ended_badly"), do: gettext("Every state that ended badly")

  # The chosen states as family words when they are whole families ("ended badly", "alive,
  # ended badly"); nil otherwise.
  defp family_words(states) do
    case Filters.families_of(states) do
      nil -> nil
      keys -> Enum.map_join(keys, ", ", &family_word/1)
    end
  end

  defp state_words(states), do: Enum.map_join(states, ", ", &state_label/1)

  defp family_word("alive"), do: gettext("alive")
  defp family_word("ended_well"), do: gettext("ended well")
  defp family_word("cancelled"), do: gettext("cancelled")
  defp family_word("paused"), do: gettext("stopped")
  defp family_word("ended_badly"), do: gettext("ended badly")

  # The funnel empty state's title: the family in the sentence when the states are exactly
  # one family ("No runs ended badly in the last 7 days."), the plain title otherwise.
  defp empty_title(%Filters{states: states} = filters) do
    case Filters.families_of(states) do
      [key] -> empty_family_title(key, Filters.range_phrase(filters))
      _other -> gettext("No runs match these filters")
    end
  end

  defp empty_family_title("alive", nil), do: gettext("No runs alive.")
  defp empty_family_title("ended_well", nil), do: gettext("No runs ended well.")
  defp empty_family_title("cancelled", nil), do: gettext("No runs cancelled.")
  defp empty_family_title("paused", nil), do: gettext("No runs stopped.")
  defp empty_family_title("ended_badly", nil), do: gettext("No runs ended badly.")

  defp empty_family_title("alive", range),
    do: gettext("No runs alive %{range}.", range: range)

  defp empty_family_title("ended_well", range),
    do: gettext("No runs ended well %{range}.", range: range)

  defp empty_family_title("cancelled", range),
    do: gettext("No runs cancelled %{range}.", range: range)

  defp empty_family_title("paused", range),
    do: gettext("No runs stopped %{range}.", range: range)

  defp empty_family_title("ended_badly", range),
    do: gettext("No runs ended badly %{range}.", range: range)

  defp facet_options(facets, name), do: (facets[name] || %{options: []}).options
  defp facet_total(facets, name), do: facets[name] && facets[name].total

  # A chosen value that the data no longer offers still shows in its section, so it can be
  # read.
  defp with_chosen(options, nil, _label), do: options || []

  defp with_chosen(options, value, label) do
    options = options || []

    if Enum.any?(options, fn {_label, v, _count} -> v == value end),
      do: options,
      else: [{label, value, 0} | options]
  end

  # A runtime and a host are what the runs reported: `filter_options/1` shows each label
  # as a text Forager sent, marked where nothing is left of it, so it is given as sent; an
  # option's value stays as sent, which the filter matches. A node is named by the
  # organisation.
  defp shown_options(options, _name), do: options

  # A filter's value as a section and a token show it: a host, a runtime or a target may
  # be a text Forager sent, shown as one is (`Apiary.ExternalText.present/1`), or marked
  # (`Apiary.ExternalText.marked/1`) where nothing is left of it, since the filter matches
  # it as sent. The page's texts are unchanged by it.
  defp shown(value) when is_binary(value) and value != "",
    do: Apiary.ExternalText.present(value) || Apiary.ExternalText.marked(value)

  defp shown(value), do: value

  # What the sidebar carries of the target the list is narrowed to, its names shown so.
  defp shown_carried(%{system: system, path: path} = carried),
    do: %{carried | system: shown(system), path: shown(path)}

  defp shown_carried(nil), do: nil

  defp range_value(%Filters{from: nil, to: nil, since: since}), do: since
  defp range_value(%Filters{}), do: nil
end

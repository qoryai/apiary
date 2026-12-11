defmodule ApiaryWeb.ActivityLive do
  @moduledoc """
  The organisation's audit trail, a page of the organisation's sidebar beside its
  overview: `/:org/audit-log`, where its paths before, `/:org/settings/audit-log` (a
  section of the settings) and `/:org/activity`, send on with their query
  (`ApiaryWeb.MovedController`). It is a record the organisation reads, not a setting, so
  it has no second column. Every change a
  person, an access key or the instance made to what the organisation holds, newest
  first, a page of fifty at a time (`Apiary.Audit.list_entries/3`), for a reader who may
  `audit.read`.

  One row per entry: when (relative, the full time on hover), who (a person by the email
  address their account has now, "Former member" once the account is deleted; an access
  key by its label and key id; the instance as Qory), what, as a sentence, on what (and in
  which workspace; a workspace marked for deletion is named until it is purged), and a
  short before and after. Names are looked up when the page reads, never stored in the
  trail (`Apiary.Audit.names/2`). The words for each action are the describers'
  (`ApiaryWeb.Activity.Describer`): the edition's for its actions, the core's for the rest.
  Who is `ApiaryWeb.Activity.Actor`'s, which the edition may say instead
  (`c:ApiaryWeb.Edition.activity_actor/2`).

  The workspace (`workspace_id`: `workspace` is the path's word for a slug), the action
  and the page are query parameters; a value the page does not know is left out. The
  entries are read off the socket's process (`start_async`): the first render is the
  table's skeleton, a later read keeps what is on screen until the new page arrives.
  """
  use ApiaryWeb, :live_view
  on_mount {ApiaryWeb.Access, :"audit.read"}

  alias Apiary.{Access, Audit, Features, Organisations, Processes}
  alias ApiaryWeb.Activity.{Actor, Describer}

  # A page past the last is said to be empty; one this far is not read at all.
  @page_max 10_000

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:audit_log}
    >
      <:crumb>{gettext("Audit log")}</:crumb>

      <div id="audit-log" class="grid grid-cols-[minmax(0,1fr)] gap-5">
        <.page_header title={gettext("Audit log")}>
          <:description>
            {gettext(
              "Every change made to this organisation and its workspaces: who made it, when, and what it changed."
            )}
          </:description>
        </.page_header>
        <ApiaryWeb.Extension.slot name={:activity_toolbar} scope={@current_scope} />

        <div class="grid grid-cols-[minmax(0,1fr)] gap-4">
          <.filter_bar
            id="activity-filters"
            clear={
              filtered?(@filters) &&
                page_path(@current_scope, %{@filters | workspace_id: nil, action: nil, page: 1})
            }
          >
            <.filter
              id="filter-workspace"
              name="workspace_id"
              label={gettext("Workspace")}
              value={@filters.workspace_id}
              options={
                narrowed(
                  for(w <- @workspaces, do: {w.name, w.id, nil}),
                  @narrow["workspace_id"],
                  @filters.workspace_id
                )
              }
              query={@narrow["workspace_id"]}
              remove={page_path(@current_scope, %{@filters | workspace_id: nil, page: 1})}
            />
            <.filter
              name="action"
              label={gettext("Action")}
              value={@filters.action}
              options={
                narrowed(
                  for({value, label} <- action_options(@current_scope), do: {label, value, nil}),
                  @narrow["action"],
                  @filters.action
                )
              }
              query={@narrow["action"]}
              search_label={gettext("Find an action")}
              remove={page_path(@current_scope, %{@filters | action: nil, page: 1})}
            />
            <ApiaryWeb.Extension.slot name={:activity_filters} scope={@current_scope} />
          </.filter_bar>

          <.notice :if={@load_error} kind={:error} class="max-w-[80ch]">
            <span id="activity-error">
              {gettext(
                "The audit log could not be loaded. Reload the page; if it keeps happening, Qory Apiary's log has the reason."
              )}
            </span>
          </.notice>

          <div
            :if={is_nil(@rows) && !@load_error}
            id="activity-loading"
            class="overflow-hidden rounded-box border border-line bg-base-100 shadow-xs"
            aria-busy="true"
          >
            <span class="sr-only">{gettext("Loading the audit log")}</span>
            <div
              :for={n <- 1..8}
              class="flex items-center gap-6 border-b border-line px-4 py-3.5 last:border-b-0"
            >
              <span class="skeleton q-skel w-16"></span>
              <span class={["skeleton q-skel", if(rem(n, 2) == 0, do: "w-40", else: "w-28")]}></span>
              <span class="skeleton q-skel w-32"></span>
              <span class="skeleton q-skel w-24 max-md:hidden"></span>
            </div>
          </div>

          <div :if={@rows == [] && @filters.page > 1} id="activity-past-end">
            <.empty_state
              icon="hero-clipboard-document-list"
              tone="neutral"
              title={gettext("No entries on this page")}
            >
              {gettext("The audit log has fewer pages than that.")}
              <:actions>
                <.button
                  id="activity-first-page"
                  patch={page_path(@current_scope, %{@filters | page: 1})}
                >
                  {gettext("Go to the first page")}
                </.button>
              </:actions>
            </.empty_state>
          </div>

          <div :if={@rows == [] && @filters.page == 1} id="activity-empty">
            <.empty_state
              icon="hero-clipboard-document-list"
              tone="neutral"
              title={
                if filtered?(@filters),
                  do: gettext("No entries match these filters"),
                  else: gettext("No entries yet")
              }
            >
              {if filtered?(@filters),
                do: gettext("Clear the filters to see every change."),
                else:
                  gettext("Changes to the organisation, its workspaces, members and keys show here.")}
            </.empty_state>
          </div>

          <div :if={@rows not in [nil, []]} aria-busy={to_string(@loading)}>
            <.table id="activity" label={gettext("Audit log")} rows={@rows} row_id={&"entry-#{&1.id}"}>
              <:col :let={row} label={gettext("When")}>
                <.relative_time id={"entry-#{row.id}-time"} at={row.at} />
              </:col>
              <:col :let={row} label={gettext("Who")} from="sm">
                <Actor.actor actor={row.actor} id={"entry-#{row.id}-actor"} />
              </:col>
              <:col :let={row} label={gettext("What")} kind="title">
                <span id={"entry-#{row.id}-action"} class="q-parts">{row.sentence}</span>
              </:col>
              <:col :let={row} label={gettext("Subject")}>
                <span id={"entry-#{row.id}-subject"} class="flex min-w-0 items-baseline gap-2">
                  <span
                    class="q-cut shrink-[1000] max-w-[48ch]"
                    title={Apiary.ExternalText.line(row.subject.text)}
                  >
                    <.link :if={row.subject.href} navigate={row.subject.href} class="hover:underline">
                      <.subject_text subject={row.subject} />
                    </.link>
                    <.subject_text :if={!row.subject.href} subject={row.subject} />
                  </span>
                  <.place_words :if={row.place} place={row.place} />
                </span>
              </:col>
              <:col :let={row} label={gettext("Change")} kind="faint" from="md">
                <span id={"entry-#{row.id}-change"} class="grid">
                  <span :for={line <- row.change} class="q-parts"><.rich text={line} /></span>
                </span>
              </:col>
            </.table>
          </div>

          <nav
            :if={@rows not in [nil, []] && (@filters.page > 1 || @more?)}
            id="activity-pages"
            class="flex items-center justify-end gap-2"
            aria-label={gettext("Pages")}
          >
            <.button
              :if={@filters.page > 1}
              id="activity-newer"
              size="sm"
              patch={page_path(@current_scope, %{@filters | page: @filters.page - 1})}
            >
              <.icon name="hero-chevron-left-micro" class="size-4" /> {gettext("Newer")}
            </.button>
            <.button
              :if={@more?}
              id="activity-older"
              size="sm"
              patch={page_path(@current_scope, %{@filters | page: @filters.page + 1})}
            >
              {gettext("Older")} <.icon name="hero-chevron-right-micro" class="size-4" />
            </.button>
          </nav>
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :place, :string, required: true

  # Where an entry happened, beside its subject, up to its cap: it gives way down to a
  # floor of five letters, so the table holds it in its box on a phone. The words are
  # bound once, so what shows and the title cannot differ.
  defp place_words(assigns) do
    assigns = assign(assigns, :words, gettext("in %{workspace}", workspace: assigns.place))

    ~H"""
    <span class="q-faint q-cut shrink min-w-[5ch] max-w-[min(28ch,20cqi)]" title={@words}>
      {@words}
    </span>
    """
  end

  attr :subject, :map, required: true

  defp subject_text(%{subject: %{mono: true}} = assigns) do
    ~H"""
    <.external_text text={@subject.text} class="font-mono text-[12px]" />
    """
  end

  defp subject_text(assigns) do
    ~H"""
    <.external_text text={@subject.text} />
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     assign(socket,
       page_title: gettext("Audit log · %{organisation}", organisation: scope.organisation.name),
       workspaces: Organisations.list_workspaces(scope),
       filters: %{workspace_id: nil, action: nil, page: 1},
       narrow: %{},
       rows: nil,
       more?: false,
       loading: false,
       load_error: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(:filters, parse(params, socket.assigns)) |> load()}
  end

  @impl true
  def handle_event("filter", %{"_filter" => name} = params, socket)
      when name in ~w(workspace_id action) do
    value = if params[name] in [nil, ""], do: nil, else: params[name]
    key = if name == "workspace_id", do: :workspace_id, else: :action
    filters = socket.assigns.filters |> Map.put(key, value) |> Map.put(:page, 1)

    {:noreply,
     push_patch(socket,
       to: page_path(socket.assigns.current_scope, parse(to_params(filters), socket.assigns))
     )}
  end

  def handle_event("filter", _params, socket), do: {:noreply, socket}

  # What the reader typed in a filter's box, which narrows its options (`narrowed/3`).
  def handle_event("narrow", %{"_filter" => name, "q" => q}, socket)
      when name in ~w(workspace_id action) and is_binary(q) do
    {:noreply,
     assign(socket, :narrow, Map.put(socket.assigns.narrow, name, String.slice(q, 0, 256)))}
  end

  def handle_event("narrow", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:load, {:ok, {filters, {:ok, page, names}}}, socket) do
    if filters == socket.assigns.filters do
      scope = socket.assigns.current_scope
      workspaces = Map.new(socket.assigns.workspaces, &{&1.id, &1})
      workflows = workflow_names(page.entries, workspaces)

      {:noreply,
       assign(socket,
         rows: Enum.map(page.entries, &row(&1, names, scope, workspaces, workflows)),
         more?: page.more?,
         loading: false,
         load_error: false
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_async(:load, _result, socket) do
    {:noreply, assign(socket, loading: false, load_error: true)}
  end

  defp load(socket) do
    %{current_scope: scope, filters: filters} = socket.assigns

    if connected?(socket) do
      socket
      |> assign(:loading, true)
      |> start_async(:load, fn ->
        answer =
          with {:ok, page} <-
                 Audit.list_entries(
                   scope,
                   %{
                     workspace_id: filters.workspace_id,
                     action: filters.action,
                     first_versions: Features.visible?(scope, :security)
                   },
                   filters.page
                 ) do
            {:ok, page, Audit.names(scope, page.entries)}
          end

        {filters, answer}
      end)
    else
      socket
    end
  end

  ## Filters

  defp parse(params, %{workspaces: workspaces, current_scope: scope}) do
    workspace = Enum.find(workspaces, &(&1.id == params["workspace_id"]))
    action = if List.keymember?(action_options(scope), params["action"], 0), do: params["action"]

    page =
      case Integer.parse(to_string(params["page"] || "")) do
        {n, ""} when n > 1 -> min(n, @page_max)
        _ -> 1
      end

    %{workspace_id: workspace && workspace.id, action: action, page: page}
  end

  defp to_params(filters) do
    %{
      "workspace_id" => filters.workspace_id,
      "action" => filters.action,
      "page" => to_string(filters.page)
    }
  end

  defp filtered?(filters), do: not is_nil(filters.workspace_id) or not is_nil(filters.action)

  # A filter's options whose words hold what the reader typed in its box, whatever the
  # case; the chosen value stays, so that its chip still names it. Every value is on the
  # page already: the narrowing reads nothing.
  defp narrowed(options, query, chosen) do
    case String.downcase(String.trim(query || "")) do
      "" ->
        options

      text ->
        Enum.filter(options, fn {label, value, _count} ->
          value == chosen or String.contains?(String.downcase(label), text)
        end)
    end
  end

  defp page_path(scope, filters) do
    query =
      for {key, value} <- [
            workspace_id: filters.workspace_id,
            action: filters.action,
            page: filters.page > 1 && filters.page
          ],
          value,
          do: {key, value}

    if query == [],
      do: ~p"/#{scope.organisation}/audit-log",
      else: ~p"/#{scope.organisation}/audit-log?#{query}"
  end

  # The actions a reader can filter by: those that change something, of the features and
  # the parts the reader is shown (`Apiary.Access.shown_as/1`), that every describer offers
  # the reader, each by the words of its filter.
  defp action_options(scope) do
    describers = Describer.describers()

    for action <- Audit.audited_actions(),
        shown?(scope, Access.shown_as(action)),
        Enum.all?(describers, & &1.offered?(scope, action)),
        do: {Atom.to_string(action), action_label(describers, action, scope)}
  end

  defp shown?(_scope, nil), do: true
  defp shown?(scope, feature), do: Features.visible?(scope, feature)

  # Each describer's words for the reader where it has them (`label/2`), else its words.
  defp action_label(describers, action, scope) do
    Enum.find_value(describers, fn describer ->
      if Code.ensure_loaded?(describer) and function_exported?(describer, :label, 2),
        do: describer.label(action, scope),
        else: describer.label(action)
    end) || Atom.to_string(action)
  end

  ## One row

  # The workflow names of each workspace in use that an entry with a workflow is in
  # (`Apiary.Processes.workflow_names/1`), by the workspace's id: read once per page.
  defp workflow_names(entries, workspaces) do
    for %{workspace_id: id, details: %{"workflow" => workflow}} <- entries,
        is_binary(workflow),
        workspace = workspaces[id],
        uniq: true,
        into: %{},
        do: {id, Processes.workflow_names(workspace)}
  end

  # An entry's details with its workflow's name in place of its id, so the describers say
  # the name (`Apiary.Processes.workflow_name/2`); a workflow the harness no longer lists
  # keeps its id.
  defp named_workflow(%{"workflow" => workflow} = details, names) when is_binary(workflow),
    do: Map.put(details, "workflow", Processes.workflow_name(names, workflow))

  defp named_workflow(details, _names), do: details

  # `workspaces` are those in use, whose pages a subject links to; a workspace marked for
  # deletion is named, from `names`, and linked to nowhere. The words are the describers'
  # (`ApiaryWeb.Activity.Describer`): the edition's first, then the core's. `workflows` are
  # the workflow names of each workspace (`workflow_names/2`).
  defp row(entry, names, scope, workspaces, workflows) do
    describers = Describer.describers()
    action = Audit.action(entry)
    workspace = entry.workspace_id && workspaces[entry.workspace_id]
    place = entry.workspace_id && names.workspaces[entry.workspace_id]

    %{
      id: entry.id,
      at: entry.inserted_at,
      actor: Actor.of(entry, names, scope),
      sentence: first(describers, :sentence, [action, entry, names]) || gettext("Made a change"),
      subject:
        first(describers, :subject, [entry, action, names, scope, workspace]) ||
          Describer.text(gettext("n/a")),
      place: if(entry.subject_kind != "workspace", do: place),
      change:
        describers
        |> first(:change, [
          action,
          entry.before || %{},
          entry.after || %{},
          named_workflow(entry.details || %{}, Map.get(workflows, entry.workspace_id, %{}))
        ])
        |> List.wrap()
    }
  end

  # The first answer of the describers that is not nil.
  defp first(describers, fun, args),
    do: Enum.find_value(describers, &apply(&1, fun, args))
end

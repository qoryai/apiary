defmodule ApiaryWeb.ChangeRequestLive.Index do
  # A workspace's Change requests: the open change requests of the collections that it has
  # (`Apiary.ChangeRequests.Page`), those that runs opened and those that an adapter
  # reported. "Change requests" is the page's name in every kind of workspace.
  #
  # **The list.** One Filter menu (the collections, in their sources' word, Linked and
  # State), the filters in force as tokens, each with its ×, then Clear and how many
  # change requests there are, a page of rows
  # (`ApiaryWeb.ChangeRequestListComponents.change_request_row/1`), and the pager, Newer
  # and Older. Everything that the list shows is in the address: `collection`, `linked`,
  # `state`, and a page's cursor, `after` or `before`. The page hands each to
  # `Apiary.ChangeRequests.Page.list_open/2`, which checks it: a value it does not know
  # matches nothing.
  #
  # **Link to a work item.** A member who may (`work_item.link_change`) opens a form in a
  # seen row, one at a time, and gives the work item's number; the page links through
  # `Apiary.ChangeRequests.Links.link_by_member/3`. `:link` is the open form, `%{id:,
  # value:, error:}` with the change request's public id, or nil. `:focus` is where the
  # focus goes, `{count, id}`, an element's id; the count makes each move a new one.
  #
  # **Take in.** A reader who may take work in (`work_item.take_in`), while the workflow
  # model is on and a stage can start the work, has Take in on each seen row that a run
  # can write to and no work item holds: it leads to the row's Take in page
  # (`ApiaryWeb.ChangeRequestLive.TakeIn`).
  #
  # **Live.** The page listens on the topics of its workspace's change requests and work
  # items (`Apiary.ChangeRequests.subscribe/1`, `Apiary.WorkItems.subscribe/1`). A message
  # carries ids only: the page reads what it shows again, with its scope, once for the
  # messages of `@coalesce_ms`, as one report of an adapter can send a message for each of
  # its change requests.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :factory
  on_mount {ApiaryWeb.Access, :"work_item.read"}

  alias Apiary.{Access, ChangeRequests, ExternalText, Features, Processes, Stages, WorkItems}
  alias Apiary.ChangeRequests.{ChangeRequest, Links, Page}
  alias Apiary.WorkItems.WorkItem

  alias ApiaryWeb.{
    ChangeRequestComponents,
    ChangeRequestListComponents,
    SourceComponents
  }

  @filters [:collection, :linked, :state]
  @most_values 100

  # How long the page gathers messages before it reads again.
  @coalesce_ms 250

  # The most collections that the menu lists before a search.
  @most_offered 50

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:change_requests}
    >
      <:crumb>{gettext("Change requests")}</:crumb>

      <.page_header title={gettext("Change requests")} />

      <ChangeRequestListComponents.no_change_requests
        :if={@page && empty?(@page, @params)}
        id="change-requests-empty"
        icon={Layouts.change_requests_icon(@current_scope)}
        connect_path={connect_path(@current_scope, @nouns)}
      />

      <div :if={@page && !empty?(@page, @params)} id="change-requests" class="flex flex-col gap-3">
        <div id="change-requests-bar" class="q-bar">
          <span class="q-grow"></span>
          <.filter_menu id="change-requests-filter" count={length(tokens(assigns))}>
            <:section
              :for={key <- filters()}
              key={Atom.to_string(key)}
              label={filter_label(key, @nouns)}
              icon={filter_icon(key)}
              value={value_words(assigns, key)}
            >
              <.filter_options
                id={"change-requests-filter-#{key}"}
                name={Atom.to_string(key)}
                label={filter_label(key, @nouns)}
                multiple={key != :linked}
                values={Map.fetch!(@params, key)}
                options={options(assigns, key)}
                total={key == :collection && length(narrowed(assigns))}
                query={key == :collection && @narrow}
              />
            </:section>
          </.filter_menu>
        </div>

        <%!-- Always there, so a screen reader hears what a filter left. --%>
        <div id="change-requests-status" role="status" class="q-status">
          <.filter_tokens
            id="change-requests-tokens"
            clear={list_path(@current_scope, no_filters())}
          >
            <:token
              :for={token <- tokens(assigns)}
              id={"change-requests-token-#{token.key}"}
              patch={list_path(@current_scope, Map.put(filters_of(@params), token.key, []))}
              label={token.remove}
            >
              <%!-- The space after the key is in its text: a token is a flex row, which
              drops the white space between its elements. --%>
              <span class="q-tok-k">{token.label}:{" "}</span>
              <b
                class={["q-tok-v", token.key == :collection && "q-mono"]}
                title={Enum.join(token.values, ", ")}
              >
                <span :for={{value, i} <- Enum.with_index(token.values)}>{if i > 0,
                  do: ", "}<bdi>{value}</bdi></span>
              </b>
            </:token>
            <span id="change-requests-match" class="ml-auto text-[0.8125rem] text-muted tabular-nums">
              {count_words(@page.total)}
            </span>
          </.filter_tokens>
          <p
            :if={tokens(assigns) == []}
            id="change-requests-match"
            class="text-[0.8125rem] text-muted tabular-nums"
          >
            {count_words(@page.total)}
          </p>
        </div>

        <ul :if={@page.rows != []} id="change-requests-rows" class="q-crl">
          <ChangeRequestListComponents.change_request_row
            :for={row <- @page.rows}
            id={"change-request-#{row.id}"}
            row={row}
            scope={@current_scope}
            now={@now}
            may_link={@may_link}
            link={if @link && @link.id == row.id, do: @link}
          >
            <:take_in :let={row} :if={@may_take_in}>
              <.link
                id={"change-request-#{row.id}-take-in"}
                navigate={take_in_path(@current_scope, row.id)}
                class="btn btn-sm"
              >
                {gettext("Take in")}
              </.link>
            </:take_in>
          </ChangeRequestListComponents.change_request_row>
        </ul>

        <.pager
          :if={@page.prev || @page.next}
          id="change-requests-pager"
          prefix="change-requests-pager"
          first={@page.first}
          last={@page.first + length(@page.rows) - 1}
          total={@page.total}
          previous={
            @page.prev &&
              list_path(@current_scope, Map.put(filters_of(@params), :before, @page.prev))
          }
          next={
            @page.next && list_path(@current_scope, Map.put(filters_of(@params), :after, @page.next))
          }
          previous_label={gettext("Newer")}
          next_label={gettext("Older")}
        />
      </div>

      <span
        :if={elem(@focus, 1)}
        id={"change-requests-focus-#{elem(@focus, 0)}"}
        hidden
        phx-mounted={JS.focus(to: "##{elem(@focus, 1)}")}
      ></span>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if connected?(socket) do
      ChangeRequests.subscribe(scope)
      WorkItems.subscribe(scope)
    end

    {:ok,
     assign(socket,
       page_title: gettext("Change requests"),
       params: nil,
       page: nil,
       now: DateTime.utc_now(),
       collections: [],
       nouns: [],
       narrow: nil,
       may_link: false,
       link: nil,
       focus: {0, nil},
       reload_scheduled: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(:params, read(params)) |> load()}
  end

  # A section of the Filter menu sent its values.
  @impl true
  def handle_event("filter", %{"_filter" => name} = params, socket) do
    case Enum.find(@filters, &(Atom.to_string(&1) == name)) do
      nil ->
        {:noreply, socket}

      key ->
        filters = socket.assigns.params |> filters_of() |> Map.put(key, many(params[name]))
        {:noreply, push_patch(socket, to: list_path(socket.assigns.current_scope, filters))}
    end
  end

  # The box above the collections: those whose title has the words.
  def handle_event("narrow", %{"_filter" => "collection", "q" => q}, socket) when is_binary(q),
    do: {:noreply, assign(socket, :narrow, q)}

  def handle_event(event, _params, socket) when event in ["filter", "narrow"],
    do: {:noreply, socket}

  # Link to a work item. A reader who may not, or a row that has no such act, gets nothing.
  def handle_event("link", %{"change" => id}, socket) do
    link = %{id: id, value: "", error: nil}
    {:noreply, socket |> assign(:link, link) |> still_open()}
  end

  # The number as it is typed, so a page drawn again keeps it.
  def handle_event("link_draft", %{"number" => number}, %{assigns: %{link: %{} = link}} = socket)
      when is_binary(number),
      do: {:noreply, assign(socket, :link, %{link | value: number})}

  def handle_event("link_number", %{"number" => number}, %{assigns: %{link: %{} = link}} = socket)
      when is_binary(number) do
    scope = socket.assigns.current_scope
    socket = assign(socket, :link, %{link | value: number})
    number = number |> String.trim() |> String.trim_leading("#")

    with %WorkItem{} = work_item <- WorkItems.get_by_number(scope, number),
         {:open, %ChangeRequest{} = row} <- {:open, Page.get_seen(scope, link.id)},
         {:ok, _link} <- Links.link_by_member(scope, work_item, row) do
      {:noreply, socket |> assign(:link, nil) |> load() |> focus_row(link.id)}
    else
      _none when number == "" ->
        {:noreply, refused(socket, gettext("Enter a number."))}

      none when none in [nil, {:error, :not_found}, {:error, :not_live}] ->
        {:noreply, refused(socket, gettext("No open work item #%{number}.", number: number))}

      {:error, :already_linked} ->
        {:noreply, refused(socket, gettext("Already linked."))}

      # The row is gone, or the reader may not link it any more.
      _refusal ->
        {:noreply, socket |> assign(:link, nil) |> load() |> focus_row(link.id)}
    end
  end

  def handle_event("cancel_link", _params, %{assigns: %{link: %{id: id}}} = socket),
    do: {:noreply, socket |> assign(:link, nil) |> focus_row(id)}

  def handle_event(event, _params, socket)
      when event in ["link", "link_draft", "link_number", "cancel_link"],
      do: {:noreply, socket}

  # A change request or a work item of the workspace changed: the page reads what it shows
  # again, with its scope, whatever the messages name.
  @impl true
  def handle_info({changed, _ids}, socket)
      when changed in [:change_requests_changed, :work_items_changed] do
    if socket.assigns.reload_scheduled do
      {:noreply, socket}
    else
      Process.send_after(self(), :reload, @coalesce_ms)
      {:noreply, assign(socket, :reload_scheduled, true)}
    end
  end

  def handle_info(:reload, %{assigns: %{link: was}} = socket) do
    socket = socket |> assign(:reload_scheduled, false) |> load()

    if was && !socket.assigns.link,
      do: {:noreply, focus_row(socket, was.id)},
      else: {:noreply, socket}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      page: Page.list_open(scope, socket.assigns.params),
      collections: Page.collections(scope),
      nouns: Links.collection_nouns(scope.workspace.id),
      may_link: Access.can?(scope, :"work_item.link_change", scope.workspace),
      may_take_in: may_take_in?(scope),
      now: DateTime.utc_now()
    )
    |> still_open()
  end

  # Take in is on the rows for a reader who may take work in, while the workflow model is
  # on and a stage of the workspace's current process version can start the work
  # (`Stages.start_stages/1`). A workspace with no version yet has none: the read writes
  # nothing.
  defp may_take_in?(scope) do
    Features.visible?(scope, :workflow_model) and
      Access.can?(scope, :"work_item.take_in", scope.workspace) and
      case Processes.current_or_nil(scope.workspace) do
        nil -> false
        version -> Stages.start_stages(version) != []
      end
  end

  defp take_in_path(scope, id),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/change-requests/#{id}/take-in"

  # The form stays open while the page lists its row, for a reader who may link it.
  defp still_open(%{assigns: %{link: %{id: id}}} = socket),
    do: if(links?(socket, id), do: socket, else: assign(socket, :link, nil))

  defp still_open(socket), do: socket

  # Whether the row `id` has Link to a work item on the page.
  defp links?(%{assigns: %{may_link: may_link, page: page}}, id),
    do: may_link and Enum.any?(page.rows, &(&1.id == id and &1.origin == :seen))

  # The focus once the form of the row `id` closed: the menu that opened it, or where the
  # row or its menu is gone the Filter button, or what an empty page says.
  defp focus_row(%{assigns: %{page: page, params: params}} = socket, id) do
    cond do
      links?(socket, id) -> focus(socket, "change-request-#{id}-more-button")
      empty?(page, params) -> focus(socket, "change-requests-empty")
      true -> focus(socket, "change-requests-filter-button")
    end
  end

  defp refused(%{assigns: %{link: %{id: id} = link}} = socket, error) do
    socket
    |> assign(:link, %{link | error: error})
    |> focus("change-request-#{id}-link-number")
  end

  defp focus(socket, id),
    do: update(socket, :focus, fn {count, _id} -> {count + 1, id} end)

  ## The address

  # The params of the address: a filter's values are a list of strings, and a value that
  # is not a string is one that matches nothing (`""` in a list, `:invalid` alone).
  defp read(params) do
    %{
      collection: many(params["collection"]),
      linked: many(params["linked"]),
      state: many(params["state"]),
      after: one(params["after"]),
      before: one(params["before"])
    }
  end

  defp many(none) when none in [nil, ""], do: []
  defp many(value) when is_binary(value), do: [value]

  defp many(values) when is_list(values) do
    values
    |> Enum.take(@most_values)
    |> Enum.map(fn value -> if is_binary(value), do: value, else: "" end)
  end

  defp many(_value), do: [""]

  defp one(none) when none in [nil, ""], do: nil
  defp one(value) when is_binary(value), do: value
  defp one(_value), do: :invalid

  defp filters, do: @filters
  defp filters_of(params), do: Map.take(params, @filters)
  defp no_filters, do: Map.new(@filters, &{&1, []})

  # The list with `params`, its first page unless they have a cursor. A page has at most
  # one value of `linked`, so the address has it alone.
  defp list_path(scope, params) do
    query =
      for key <- @filters ++ [:after, :before],
          value = if(key == :linked, do: List.first(params.linked), else: params[key]),
          value not in [nil, []],
          do: {key, value}

    ~p"/#{scope.organisation}/#{scope.workspace}/change-requests?#{query}"
  end

  ## What the page says

  # No change request at all, under no filter.
  defp empty?(page, params), do: page.total == 0 and Enum.all?(@filters, &(params[&1] == []))

  # Where a workspace that has no collection connects a work source, for a person who may.
  defp connect_path(scope, []) do
    if Access.can?(scope, :"adapter.connect", scope.organisation),
      do: ~p"/#{scope.organisation}/#{scope.workspace}/set-up/sources"
  end

  defp connect_path(_scope, _nouns), do: nil

  defp count_words(n),
    do:
      ngettext("%{number} change request", "%{number} change requests", n,
        number: Format.number(n)
      )

  defp filter_label(:collection, nouns), do: SourceComponents.collection_label(nouns)
  defp filter_label(:linked, _nouns), do: gettext("Linked")
  defp filter_label(:state, _nouns), do: gettext("State")

  defp filter_icon(:collection), do: "hero-folder"
  defp filter_icon(:linked), do: "hero-link"
  defp filter_icon(:state), do: "hero-signal"

  defp remove_words(:collection, nouns),
    do:
      gettext("Remove the %{collection} filter",
        collection: SourceComponents.collection(nouns, :or)
      )

  defp remove_words(:linked, _nouns), do: gettext("Remove the linked filter")
  defp remove_words(:state, _nouns), do: gettext("Remove the state filter")

  # A section's values, `{label, value, count}`: of the collections those that the search
  # leaves, then each chosen one that is not among them.
  defp options(assigns, :collection) do
    offered = assigns |> narrowed() |> Enum.take(@most_offered)
    chosen = assigns.params.collection -- Enum.map(offered, & &1.key)

    Enum.map(offered, &{sent_words(&1.label), &1.key, &1.count}) ++
      Enum.map(chosen, &{words(assigns, :collection, &1), &1, nil})
  end

  defp options(_assigns, :linked),
    do: for(value <- ["yes", "no"], do: {linked_words(value), value, nil})

  defp options(_assigns, :state),
    do: for(state <- Page.states(), do: {state_words(state), Atom.to_string(state), nil})

  defp narrowed(%{narrow: narrow, collections: collections}) do
    words = String.downcase(narrow || "")

    Enum.filter(
      collections,
      &(&1.count > 0 and String.contains?(String.downcase(&1.label), words))
    )
  end

  defp value_words(assigns, key) do
    case assigns.params[key] do
      [] -> nil
      values -> Enum.map_join(values, ", ", &words(assigns, key, &1))
    end
  end

  # The tokens of the filters in force, in the Filter menu's order.
  defp tokens(assigns) do
    for key <- @filters, values = assigns.params[key], values != [] do
      %{
        key: key,
        label: filter_label(key, assigns.nouns),
        values: Enum.map(values, &words(assigns, key, &1)),
        remove: remove_words(key, assigns.nouns)
      }
    end
  end

  # A filter's value as the page says it, and one that the page does not know as it is.
  defp words(assigns, :collection, id),
    do: sent_words(Enum.find_value(assigns.collections, id, &(&1.key == id && &1.label)))

  defp words(_assigns, :linked, value) when value in ["yes", "no"], do: linked_words(value)

  defp words(_assigns, :state, value) do
    case Enum.find(Page.states(), &(Atom.to_string(&1) == value)) do
      nil -> sent_words(value)
      state -> state_words(state)
    end
  end

  defp words(_assigns, _key, value), do: sent_words(value)

  defp sent_words(text), do: ExternalText.sent(text) || ""

  defp linked_words("yes"), do: gettext("Linked to a work item")
  defp linked_words("no"), do: gettext("Not linked")

  # The hint of the state's icon.
  defp state_words(:checks_failing), do: ChangeRequestComponents.state_hint(:failing)
  defp state_words(:checks_running), do: ChangeRequestComponents.state_hint(:running)
  defp state_words(state), do: ChangeRequestComponents.state_hint(state)
end

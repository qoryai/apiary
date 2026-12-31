defmodule ApiaryWeb.WorkspaceLive.Overview do
  @moduledoc """
  The workspace overview, `/:org/:workspace`: the page a member lands on after sign-in.
  With the `factory` feature, while the workspace's set-up is not finished, the page shows
  the set-up instead (`ApiaryWeb.SetUpComponents.workspace_set_up/1`): "Finish setting up
  Payments", each step of the set-up with its state, a line under its name
  (`ApiaryWeb.SetUpComponents.step_note/3`), such as the workspace's name for Name or
  "Where does work for Payments come from?" for Work sources not done, and a link to its
  page, and Continue, to the first step that is not done. A person who may not take that
  step's action (`ApiaryWeb.SetUpComponents.changes_step?/2`) reads "Payments is being set
  up" and who finishes the set-up, with no Continue.

  Once the test run passed, it shows the workspace's work (Apiary.Overview): the lists of
  what waits on the reader, is in progress, stopped and is done; the last fourteen days'
  cost, runs, finished work items and time to done; and where the work was, by the stages
  and workflows of the workspace's process. "As a table" shows the graphs' figures as text;
  the browser keeps that choice (the `OverviewGraphs` hook). A workspace with no work item
  and no run yet shows "No work items yet" and Open the Backlog.

  Each of the three parts is read in its own task, so the first paint waits for none of
  them, and one that fails says so in its place while the others show. The page listens to
  the workspace's runs and work items and reads the parts again at most once a second, one
  round at a time, and once a minute for what only time changes.

  The page belongs to `observability`. Work items belong to `factory`: for a reader who is
  not shown it, or may not read them, the page has Cost and Runs alone, and while no run
  has landed it is one box, each step read from the record; when the first run lands the
  box stays with its third step ticked and leaves at the next navigation. Its "Get the
  command" makes the command that connects the box's node in place (`get_command`), as the
  node's Access key tab does: the code lives in the page's process alone, in a function,
  shown once in the box and in no path, flash, title or log line, until the page goes, the
  command expires, it is cancelled on the tab, or the machine runs it. The page hears the
  last two on the node's topic (`Apiary.AccessKeys.subscribe/2`): a cancel brings the
  question back, a run moves the box on. A reader not shown the nodes (`node.read`; an
  edition may hide them) reads "No runs yet" in its place.
  """
  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :observability
  on_mount {ApiaryWeb.Access, :"run.read"}

  import ApiaryWeb.OverviewComponents

  alias Apiary.AccessKeys
  alias Apiary.Contract.Enrolment
  alias Apiary.Features
  alias Apiary.Gateways
  alias Apiary.Nodes
  alias Apiary.Overview
  alias Apiary.Runs
  alias Apiary.Runs.Run
  alias Apiary.WorkItems

  alias ApiaryWeb.{NodeComponents, SetUpComponents, UserAuth}
  alias ApiaryWeb.PolicyLive.Common

  @impl true
  def render(%{set_up: %{}} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:overview}
      width="read"
    >
      <:crumb>{gettext("Overview")}</:crumb>
      <.set_up_list
        workspace={@current_scope.workspace}
        set_up={@set_up}
        notes={@notes}
        continues={@continues}
        finishers={@finishers}
      />
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:overview}
      width="list"
    >
      <:crumb>{gettext("Overview")}</:crumb>

      <div id="overview" class="grid grid-cols-[minmax(0,1fr)] gap-6">
        <.page_header title={@current_scope.workspace.name} />

        <.onboarding
          :if={@checklist?}
          scope={@current_scope}
          nodes={@onboarding.nodes}
          keys={@onboarding.keys}
          may_add={@onboarding.may_add}
          may_set_limit={@onboarding.may_set_limit}
          target={@onboarding.target}
          may_key={@onboarding.may_key}
          command={@command}
          server={@onboarding.server}
          through={@onboarding.through}
          through_connected={@onboarding.through_connected}
          landed={@landed}
          box={Common.may?(@current_scope, :"node.read")}
        />

        <div :if={!@checklist? and !@live?} id="overview-empty">
          <.empty_state
            icon="hero-rectangle-stack"
            tone="neutral"
            title={gettext("No work items yet")}
            class="q-wl-empty"
          >
            <:actions>
              <.button
                id="overview-open-backlog"
                variant="primary"
                navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/backlog"}
              >
                <.icon name="hero-inbox-stack" class="size-4" />{gettext("Open the Backlog")}
              </.button>
            </:actions>
          </.empty_state>
        </div>

        <.not_loaded :if={@live? and @items? and @failed[:lists]} id="overview-lists-error" />
        <.lists
          :if={@live? and @items? and !@failed[:lists]}
          scope={@current_scope}
          lists={@lists}
          now={@now}
        />

        <section
          :if={@live?}
          id="overview-graphs"
          class="q-pulse"
          phx-hook="OverviewGraphs"
          data-table={to_string(@table?)}
          aria-labelledby="overview-graphs-h"
        >
          <header class="q-pulse-h">
            <h2 id="overview-graphs-h">{gettext("Last 14 days")}</h2>
            <button
              id="overview-table"
              type="button"
              class="q-band-do"
              aria-pressed={to_string(@table?)}
              phx-click={JS.push("table", value: %{on: !@table?})}
            >
              {if @table?, do: gettext("As graphs"), else: gettext("As a table")}
            </button>
          </header>
          <.not_loaded :if={@failed[:days]} id="overview-days-error" />
          <.vitals
            :if={!@failed[:days]}
            scope={@current_scope}
            days={@days}
            items?={@items?}
            table?={@table?}
          />
          <.not_loaded :if={@items? and @failed[:work]} id="overview-work-error" />
          <.work
            :if={@items? and !@failed[:work]}
            scope={@current_scope}
            work={@work}
            from={first_day(@today)}
            to={@today}
            by={@by}
            table?={@table?}
          />
          <div id="overview-tip" class="q-chart-tt" aria-hidden="true" phx-update="ignore"></div>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true

  defp not_loaded(assigns) do
    ~H"""
    <.notice kind={:info}>
      <span id={@id}>
        {gettext(
          "This could not be loaded. Reload the page; if it keeps happening, Qory Apiary's log has the reason."
        )}
      </span>
    </.notice>
    """
  end

  attr :workspace, :any, required: true
  attr :set_up, :map, required: true
  attr :continues, :boolean, required: true
  attr :finishers, :string, required: true, doc: "who finishes the set-up, for `continues` false"
  attr :notes, :map, required: true, doc: "each step's line, by its id"

  # The set-up while it is not finished: each step with its state, done, the next or to
  # come, its line under its name (`SetUpComponents.step_note/3`), and a link to its page;
  # then Continue, to the next, for a person who may take its action (`continues`); for
  # anyone else, who finishes the set-up in place of Continue.
  defp set_up_list(assigns) do
    ~H"""
    <section id="overview-set-up" class="grid gap-5" aria-labelledby="overview-set-up-h">
      <div class="grid gap-1">
        <h1 id="overview-set-up-h" class="text-2xl/8 font-semibold tracking-[-0.025em]">
          {if @continues,
            do: gettext("Finish setting up %{workspace}", workspace: @workspace.name),
            else: gettext("%{workspace} is being set up", workspace: @workspace.name)}
        </h1>
        <p :if={!@continues} id="overview-set-up-who" class="text-[13.5px]/5 text-muted">
          {@finishers}
        </p>
      </div>
      <ol id="overview-set-up-steps" class="q-su-list rounded-box border border-line p-2">
        <li :for={step <- @set_up.steps}>
          <.link
            id={"overview-set-up-#{step.id}"}
            navigate={step.path}
            class={["q-su-step", step_state(step, @set_up.next)]}
            aria-current={step.id == @set_up.next.id && "step"}
          >
            <span class="q-su-mark" aria-hidden="true">
              <.icon :if={step.done} name="hero-check-micro" class="size-3" />
            </span>
            <span class="q-su-text">
              <span class="q-su-nm">{step.label}</span>
              <span :if={step.done} class="sr-only">{gettext(", done")}</span>
              <small class="q-su-note">
                {@notes[step.id]}
              </small>
            </span>
          </.link>
        </li>
      </ol>
      <div :if={@continues}>
        <.button
          id="overview-set-up-continue"
          variant="primary"
          size="md"
          navigate={@set_up.next.path}
        >
          {gettext("Continue: %{step}", step: @set_up.next.label)}
        </.button>
      </div>
    </section>
    """
  end

  defp step_state(%{done: true}, _next), do: "is-done"
  defp step_state(%{id: id}, %{id: id}), do: "is-current"
  defp step_state(_step, _next), do: "is-to_come"

  ## Lifecycle

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    case SetUpComponents.workspace_set_up(scope) do
      nil ->
        {:ok, socket |> assign(:set_up, nil) |> open()}

      set_up ->
        {:ok,
         assign(socket,
           set_up: set_up,
           # Continue and its heading for a person who may take the next step's action, as
           # its page checks; for anyone else, the steps read only and who finishes them.
           continues: SetUpComponents.changes_step?(scope, set_up.next.id),
           # Who finishes the set-up, the edition's line for the next step.
           finishers: Apiary.Edition.set_up_finishers_line(scope, set_up.next.id),
           # Each step's line, read once here rather than on every render.
           notes:
             Map.new(
               set_up.steps,
               &{&1.id, SetUpComponents.step_note(scope, &1.id, &1.done)}
             ),
           page_title: scope.workspace.name <> " · " <> scope.organisation.name
         )}
    end
  end

  defp open(socket) do
    scope = socket.assigns.current_scope
    now = DateTime.utc_now()
    # With the `factory` feature, the set-up's steps take the box's place
    # (`SetUpComponents.workspace_set_up/1`).
    factory? = Features.visible?(scope, :factory)
    items? = items?(scope)
    live? = if factory?, do: not Overview.empty?(scope), else: Runs.recent_runs(scope, 1) != []

    if connected?(socket) do
      Runs.subscribe(scope)
      if items?, do: WorkItems.subscribe(scope)
      Process.send_after(self(), :refresh, window(:refresh, 60_000))
    end

    socket =
      socket
      |> assign(
        # Two organisations may each have a Main: the window names the organisation too.
        page_title: scope.workspace.name <> " · " <> scope.organisation.name,
        items?: items?,
        live?: live?,
        checklist?: not live? and not factory?,
        landed: nil,
        onboarding: if(live? or factory?, do: nil, else: read_onboarding(scope)),
        command: nil,
        now: now,
        today: Format.today(now),
        table?: false,
        by: "time",
        # The three parts, nil until their first read.
        lists: nil,
        days: nil,
        work: [],
        failed: %{},
        # The parts being read, whether a flush is on its way, and whether it loads the
        # scope again.
        reading: MapSet.new(),
        flush?: false,
        rescope?: false
      )
      |> UserAuth.on_membership_change(&membership_changed/1)

    if connected?(socket) and live?, do: load(socket), else: socket
  end

  # Whether the page shows work items: to a reader who is shown them and may read them, as
  # the reads of the graphs check no access. The page itself asks `run.read`.
  defp items?(scope),
    do: Features.visible?(scope, :factory) and Common.may?(scope, :"work_item.read")

  defp membership_changed(socket) do
    socket |> assign(:items?, items?(socket.assigns.current_scope)) |> changed()
  end

  # Each part in its own task; without work items only the days have something to show.
  defp load(%{assigns: %{current_scope: scope, items?: items?}} = socket) do
    now = DateTime.utc_now()
    zone = Format.time_zone()
    today = Format.today(now)
    socket = assign(socket, now: now, today: today)

    parts =
      if items?,
        do: [
          lists: fn -> Overview.lists(scope, now) end,
          days: fn -> Overview.days(scope, today, zone) end,
          work: fn -> Overview.work(scope, today, zone) end
        ],
        else: [days: fn -> Overview.days(scope, today, zone) end]

    Enum.reduce(parts, socket, fn {part, read}, socket ->
      socket |> update(:reading, &MapSet.put(&1, part)) |> start_async(part, read)
    end)
  end

  defp first_day(today), do: Date.add(today, -13)

  @impl true
  def handle_async(part, {:ok, read}, socket) do
    {:noreply, socket |> assign(part, read) |> read_done(part, false) |> count_waiting(part)}
  end

  def handle_async(part, {:exit, _reason}, socket),
    do: {:noreply, read_done(socket, part, true)}

  defp read_done(socket, part, failed?) do
    socket
    |> update(:reading, &MapSet.delete(&1, part))
    |> update(:failed, &Map.put(&1, part, failed?))
  end

  # The sidebar's count beside Work items, by the same read: none at nought.
  defp count_waiting(%{assigns: %{lists: %{waiting: %{count: count}}}} = socket, :lists) do
    update(socket, :nav_counts, fn counts ->
      if count > 0,
        do: Map.put(counts || %{}, :waiting_on, count),
        else: Map.delete(counts || %{}, :waiting_on)
    end)
  end

  defp count_waiting(socket, _part), do: socket

  ## Live

  @impl true
  def handle_info(
        {:run_changed, %Run{} = run},
        %{assigns: %{live?: false, checklist?: true}} = socket
      ) do
    # The first run has landed: the box ticks its third step and stays, and the graphs
    # render under it.
    {:noreply, socket |> assign(live?: true, landed: run) |> load()}
  end

  def handle_info({:run_changed, %Run{}}, socket), do: {:noreply, changed(socket)}

  def handle_info({:work_items_changed, _ids}, socket),
    do: {:noreply, socket |> assign(:rescope?, true) |> changed()}

  def handle_info(:flush, socket) do
    # As the Work items list does after a change of one: the scope is loaded again, which
    # sends away a reader who may no longer be here.
    socket = if socket.assigns.rescope?, do: UserAuth.reload_scope(socket), else: socket
    socket = assign(socket, flush?: false, rescope?: false)

    cond do
      socket.redirected -> {:noreply, socket}
      # A read that is replaced is lost, so the next round waits for this one.
      MapSet.size(socket.assigns.reading) > 0 -> {:noreply, changed(socket)}
      socket.assigns.live? -> {:noreply, load(socket)}
      socket.assigns.checklist? -> {:noreply, socket}
      Overview.empty?(socket.assigns.current_scope) -> {:noreply, socket}
      true -> {:noreply, socket |> assign(:live?, true) |> load()}
    end
  end

  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, window(:refresh, 60_000))

    if socket.assigns.checklist? and not socket.assigns.live? do
      # The box reads its steps from the record: a node, a key, a key used since.
      {:noreply,
       socket
       |> assign(:onboarding, read_onboarding(socket.assigns.current_scope))
       |> keep_command()}
    else
      {:noreply, changed(socket)}
    end
  end

  # The machine ran the box's command: the box reads its steps again and moves on, and
  # the command, spent, is let go.
  def handle_info(
        {:key_enrolled, %{node_id: node_id}},
        %{assigns: %{command: %{node: %{id: node_id}}}} = socket
      ) do
    socket = assign(socket, :onboarding, read_onboarding(socket.assigns.current_scope))
    {:noreply, drop_command(socket)}
  end

  # The box's command was cancelled, on the node's Access key tab: it is let go, and the
  # box asks again.
  def handle_info(
        {:code_cancelled, %{code_id: code_id}},
        %{assigns: %{command: %{code_id: code_id}}} = socket
      ),
      do: {:noreply, drop_command(socket)}

  # The box's command expired: it is let go, and the box asks again.
  def handle_info(
        {:command_expired, code_id},
        %{assigns: %{command: %{code_id: code_id}}} = socket
      ),
      do: {:noreply, drop_command(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  # A read again of what the page shows, once a second at most, however much changes.
  defp changed(%{assigns: %{flush?: true}} = socket), do: socket

  defp changed(socket) do
    Process.send_after(self(), :flush, window(:coalesce, 1_000))
    assign(socket, :flush?, true)
  end

  # The box's command, while its node is still the one the box names and has no key; let
  # go otherwise.
  defp keep_command(%{assigns: %{command: %{node: %{id: id}}, onboarding: onboarding}} = socket) do
    case onboarding do
      %{target: %{id: ^id}, keys: []} -> socket
      _moved_on -> drop_command(socket)
    end
  end

  defp keep_command(socket), do: socket

  defp drop_command(%{assigns: %{command: %{node: node, timer: timer}}} = socket) do
    Process.cancel_timer(timer)
    AccessKeys.unsubscribe(socket.assigns.current_scope, node)
    assign(socket, :command, nil)
  end

  defp drop_command(socket), do: socket

  ## Events

  @impl true
  def handle_event("table", %{"on" => on}, socket) when is_boolean(on),
    do: {:noreply, assign(socket, :table?, on)}

  def handle_event("work_by", %{"by" => by}, socket) when by in ~w(time runs cost),
    do: {:noreply, assign(socket, :by, by)}

  # Get the command, in the box: a code made at once for the box's node, with no label
  # hint, whatever the event carries, as on the node's Access key tab. The code is held
  # in a function, and shown in the box alone.
  def handle_event(
        "get_command",
        _params,
        %{
          assigns: %{
            checklist?: true,
            command: nil,
            onboarding: %{target: %Nodes.Node{} = target, may_key: true, keys: []}
          }
        } = socket
      ) do
    scope = socket.assigns.current_scope

    case AccessKeys.create_enrolment_code(scope, target, %{}) do
      {:ok, row, code} ->
        code = Enrolment.issued_code(code, Apiary.SigningKey.fingerprint())
        AccessKeys.subscribe(scope, target)
        wait = DateTime.diff(row.expires_at, DateTime.utc_now(), :millisecond)
        timer = Process.send_after(self(), {:command_expired, row.id}, max(wait, 0) + 1)

        {:noreply,
         assign(socket,
           command: %{
             node: target,
             code_id: row.id,
             code: fn -> code end,
             expires_at: row.expires_at,
             timer: timer
           }
         )}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> assign(:onboarding, read_onboarding(scope))
         |> put_flash(:error, only_admins_connect(scope))}

      {:error, _reason} ->
        if NodeComponents.hidden_now?(scope),
          do: {:noreply, UserAuth.reload_scope(socket)},
          else:
            {:noreply,
             socket
             |> assign(:onboarding, read_onboarding(scope))
             |> put_flash(:error, gettext("Nothing was changed. Try again."))}
    end
  end

  # Get the command where the box offers none: a second click once the command shows, or
  # an event the page never sent. One who may connect a node is shown the page as it is;
  # one the nodes are hidden from has the page's scope read again, which takes the box
  # away, as a change they hear of does (`ApiaryWeb.UserAuth.reload_scope/1`); anyone else
  # is refused, and nothing is made.
  def handle_event("get_command", _params, socket) do
    scope = socket.assigns.current_scope

    cond do
      Common.may?(scope, :"access_key.create_code") -> {:noreply, socket}
      NodeComponents.hidden_now?(scope) -> {:noreply, UserAuth.reload_scope(socket)}
      true -> {:noreply, put_flash(socket, :error, only_admins_connect(scope))}
    end
  end

  # What the empty workspace's box reads: the nodes and pools in use, their keys not
  # revoked, whether the reader may add a node, the newest node or pool that holds no
  # active key and whether the reader may give it one, and the address the command names.
  # A gateway is neither: its key connects no machine that runs, so a workspace with
  # gateways alone reads as one with no node yet.
  defp read_onboarding(scope) do
    counts = Nodes.count_nodes(scope)

    keys =
      scope
      |> AccessKeys.list_workspace_node_keys()
      |> Enum.filter(&(&1.node.kind in Nodes.Node.kinds()))

    target = keyless_target(scope, counts, keys)
    may_key? = &Apiary.Access.can?(scope, &1, target)
    # The gateway the target's choice leads to.
    through = target && Gateways.chosen(target)

    %{
      nodes: counts.node + counts.pool,
      keys: keys,
      may_add: Common.may?(scope, :"node.create"),
      may_set_limit: Common.may?(scope, :"node.set_limit"),
      target: target,
      may_key:
        not is_nil(target) and may_key?.(:"access_key.add") and
          may_key?.(:"access_key.create_code"),
      server: ApiaryWeb.Endpoint.url(),
      through: through,
      through_connected: !!through and AccessKeys.active_key?(through)
    }
  end

  # The newest node or pool in use that holds no active key (a revoked key is no key);
  # while step 2 is current, no node holds one, and it is simply the newest.
  defp keyless_target(_scope, %{node: 0, pool: 0}, _keys), do: nil

  defp keyless_target(scope, _counts, keys) do
    keyed = MapSet.new(keys, & &1.node_id)

    scope
    |> Nodes.list_nodes()
    |> Enum.filter(&(&1.kind in Nodes.Node.kinds()))
    |> Enum.reject(&MapSet.member?(keyed, &1.id))
    |> Enum.max_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.public_id}, fn -> nil end)
  end

  # In a test: `config :apiary, ApiaryWeb.WorkspaceLive.Overview, coalesce: 0`.
  defp window(name, default) do
    :apiary |> Application.get_env(__MODULE__, []) |> Keyword.get(name, default)
  end

  # Who may connect a node, in the edition's words where it has some.
  defp only_admins_connect(scope),
    do:
      ApiaryWeb.Access.who_may(
        scope,
        :"access_key.create_code",
        gettext("Only owners and admins connect a machine.")
      )
end

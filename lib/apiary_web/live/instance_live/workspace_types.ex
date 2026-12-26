defmodule ApiaryWeb.InstanceLive.WorkspaceTypes do
  @moduledoc """
  Instance settings › Workspace types, with the feature `workflow_model`, for the
  instance's admins, who may save a type's default process (`workspace_type.edit`, asked
  in the instance scope, `ApiaryWeb.Access`'s `:instance`); anyone else is
  answered as a path that does not exist. A page of the Instance level: its gate asks the
  instance whether the feature is on (`use ApiaryWeb.Features, instance: :workflow_model`).

  `/instance/workspace-types` lists each workspace type with its newest version.
  `/instance/workspace-types/:type` edits one type's default process, the stages a new
  workspace of that type starts with (`Apiary.Processes.TypeTemplates`), in two tabs
  (`ApiaryWeb.PageComponents.page_tabs/1`): Stages, at that address, has the Stages
  page's canvas and inspector; Details, at `?tab=details`, has the type's name, summary
  and "How it works" text (`Apiary.Processes.type_texts/1`), the default machine type and
  the history. The version line, Save and Discard changes are beside the tabs, on both:
  one draft has the edits of both tabs, and a switch of tabs keeps it. Save makes a new
  version at once, with its author; there are no trials and no work items. A stage's
  workflow is a dropdown of the Qory harness's workflows
  (`Apiary.Processes.TypeTemplates.workflows/1`), with the entry's workflow last when the
  list does not have it; each workflow has a check when the Qory harness lists it, else a
  cross. A gate is none or any member, since a type has no members to name. A
  `qory.process/v2` document's processes are lanes on the canvas, read only
  (`StagesLive.Canvas`): their number, name, starts and step, with no Add process. A
  `qory.process/v1` document is read as v2, one process, and a save stores v2. The history
  lists every version with its changes against the version it started from. A type key no
  type has is a path that does not exist.
  """
  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, instance: :workflow_model

  on_mount {ApiaryWeb.Access, :instance}

  alias Apiary.{Access, Processes}
  alias Apiary.Processes.{TypeTemplate, TypeTemplates}
  alias ApiaryWeb.{MachineTypeWords, People, SettingsComponents}
  alias ApiaryWeb.StagesLive.{Canvas, Draft, Editor, Inspector, Words}

  @edits Editor.events()

  @impl true
  def mount(_params, _session, socket) do
    instance = socket.assigns.scope

    if Access.can?(instance, :"workspace_type.edit", instance.organisation),
      do: {:ok, socket},
      else: raise(ApiaryWeb.NotFound)
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _params) do
    assign(socket,
      page_title: title(socket, []),
      types: TypeTemplates.list()
    )
  end

  # A switch of tabs keeps the draft: only the tab changes.
  defp apply_action(%{assigns: %{type: type}} = socket, :edit, %{"type" => type} = params),
    do: assign(socket, tab: tab(params))

  defp apply_action(socket, :edit, %{"type" => type} = params) do
    case Enum.find(TypeTemplates.list(), &(&1.type == type)) do
      nil ->
        raise ApiaryWeb.NotFound

      entry ->
        socket
        |> assign(
          tab: tab(params),
          type: type,
          declared: TypeTemplates.workflows(type),
          workflow_names: TypeTemplates.workflow_names(type),
          types: TypeTemplates.offered_types(type),
          notice: nil,
          save_errors: [],
          save_note: nil,
          stage_errors: %{},
          refused_machines: [],
          rounds_errors: %{},
          workflow_errors: %{},
          text_error: nil
        )
        |> load(entry.newest)
    end
  end

  defp tab(%{"tab" => "details"}), do: :details
  defp tab(_params), do: :stages

  defp title(socket, parts),
    do:
      SettingsComponents.page_title(
        socket.assigns.current_scope,
        :instance,
        [gettext("Workspace types") | parts]
      )

  # The editor on `version`, the newest: its document, read as v2 (`Draft.as_v2/2`, with
  # the version's id for the derived process id), and its texts as the draft, its first
  # stage selected. A save stores v2.
  defp load(socket, %TypeTemplate{} = version) do
    texts = Processes.type_texts(version)
    version = %{version | document: Draft.as_v2(version.document, version.id)}

    socket
    |> assign(
      page_title: title(socket, [texts.name]),
      name: texts.name,
      base: version,
      base_texts: texts,
      texts: texts,
      text_error: nil,
      draft: version.document,
      selected: Editor.first_id(version.document),
      versions: TypeTemplates.versions(socket.assigns.type),
      machine_types: Apiary.MachineTypes.list(),
      stage_errors: %{},
      refused_machines: [],
      rounds_errors: %{},
      workflow_errors: %{},
      save_note: nil
    )
    |> refresh()
  end

  # The draft checked against the Qory harness's workflows and the artifact types of
  # `TypeTemplates.offered_types/1`, and the canvas's view pushed.
  defp refresh(socket) do
    %{draft: draft, declared: declared, types: types} = socket.assigns

    problems = Processes.placement_check(draft, declared, types)

    socket = assign(socket, problems: problems)
    push_event(socket, "stages:view", view(socket.assigns))
  end

  defp view(assigns),
    do:
      Canvas.view(assigns.draft, :edit,
        selected: assigns.selected,
        alerts: canvas_alerts(assigns),
        marks: assigns.declared,
        names: assigns.workflow_names
      )

  defp canvas_alerts(assigns) do
    Map.new(Draft.stages(assigns.draft), fn stage ->
      {stage["id"],
       Inspector.stage_alerts(assigns.problems, stage, :qory) ++
         Map.get(assigns.stage_errors, stage["id"], [])}
    end)
  end

  @impl true
  def handle_event("select", %{"id" => id}, %{assigns: %{live_action: :edit}} = socket)
      when is_binary(id) do
    if Processes.stage(socket.assigns.draft, id),
      do:
        {:noreply,
         socket |> assign(selected: id, rounds_errors: %{}, workflow_errors: %{}) |> refresh()},
      else: {:noreply, socket}
  end

  def handle_event(event, params, %{assigns: %{live_action: :edit}} = socket)
      when event in @edits,
      do: {:noreply, Editor.edit_event(event, params, socket, &refresh/1)}

  def handle_event("edit_texts", %{"texts" => params}, %{assigns: %{live_action: :edit}} = socket)
      when is_map(params) do
    texts =
      Map.new(socket.assigns.texts, fn {text, value} ->
        # A browser sends a textarea's line ends as "\r\n"; the texts keep "\n".
        case params[Atom.to_string(text)] do
          new when is_binary(new) -> {text, String.replace(new, "\r\n", "\n")}
          _none -> {text, value}
        end
      end)

    {:noreply, assign(socket, texts: texts, text_error: nil)}
  end

  def handle_event("discard", _params, %{assigns: %{live_action: :edit}} = socket),
    do: {:noreply, socket |> fresh() |> load(socket.assigns.base)}

  def handle_event("save", _params, %{assigns: %{live_action: :edit}} = socket) do
    socket = fresh(socket)
    %{current_scope: scope, type: type, draft: draft, base: base, texts: texts} = socket.assigns

    case TypeTemplates.save(scope, type, draft, based_on: base.number, texts: texts) do
      {:ok, version} ->
        notice =
          gettext("Saved as version %{number}. New workspaces of this type start with it.",
            number: version.number
          )

        {:noreply, socket |> load(version) |> assign(notice: notice)}

      {:error, :stale} ->
        newest = TypeTemplates.newest(type)

        {:noreply,
         socket
         |> assign(save_errors: [stale(newest.number)], versions: TypeTemplates.versions(type))
         |> refresh()}

      # A text too long shows under its field, on Details.
      {:error, {too_long, text, limit}} when too_long in [:too_long, :too_many_words] ->
        {:noreply,
         socket
         |> assign(text_error: {text, too_long_line(too_long, limit)})
         |> push_patch(to: ~p"/instance/workspace-types/#{type}?tab=details")}

      {:error, errors} when is_list(errors) ->
        {:noreply, Editor.refused_document(socket, errors, &refresh/1)}

      # No longer an instance admin, or the feature is off: the page itself is not found.
      {:error, _forbidden_or_unknown} ->
        {:noreply, push_navigate(socket, to: ~p"/instance/workspace-types")}
    end
  end

  # Each action starts with no message from an earlier one.
  defp fresh(socket), do: assign(socket, notice: nil, save_errors: [], save_note: nil)

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      place={:instance}
      section={:workspace_types}
    >
      <.settings_page section={:workspace_types} title={gettext("Workspace types")} measure="list">
        <:subtitle>
          {gettext(
            "The stages a new workspace of each type starts with. A change here changes no workspace that exists."
          )}
        </:subtitle>

        <ul id="workspace-types" role="list" class="grid gap-3">
          <li
            :for={entry <- @types}
            id={"workspace-type-#{slug(entry.type)}"}
            class="flex flex-wrap items-center justify-between gap-3 rounded-box border border-base-300 p-4"
          >
            <div class="grid gap-0.5">
              <p class="font-medium">{entry.name}</p>
              <p class="text-[13px]/5 text-muted">
                {gettext("Version %{number}", number: entry.newest.number)} · {author_line(
                  entry.newest
                )}
              </p>
            </div>
            <.button
              id={"workspace-type-#{slug(entry.type)}-edit"}
              size="sm"
              navigate={~p"/instance/workspace-types/#{entry.type}"}
              aria-label={gettext("Edit the stages of %{type}", type: entry.name)}
            >
              {gettext("Edit stages")}
            </.button>
          </li>
        </ul>
      </.settings_page>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        stage: Processes.stage(assigns.draft, assigns.selected),
        dirty: assigns.draft != assigns.base.document or assigns.texts != assigns.base_texts,
        limits: TypeTemplate.limits(),
        path: ~p"/instance/workspace-types/#{assigns.type}"
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      place={:instance}
      section={:workspace_types}
    >
      <:crumb>{@name}</:crumb>

      <.settings_page section={:workspace_types} title={@name} measure="list">
        <div id="type-stages" class={["grid", @tab == :details && "gap-6"]}>
          <%!-- One row: the tabs, then the version line and the buttons at its right end. One
          draft has the edits of both tabs, so the buttons are on both. --%>
          <div class="flex max-w-[60rem] flex-wrap items-end justify-between gap-x-6 border-b border-line [&>.q-tabs]:border-b-0">
            <.page_tabs id="type-tabs" label={@name} current={@tab} place="section">
              <:tab key={:stages} patch={@path}>{gettext("Stages")}</:tab>
              <:tab key={:details} patch={"#{@path}?tab=details"}>{gettext("Details")}</:tab>
            </.page_tabs>
            <div id="type-version" class="flex min-h-10 flex-wrap items-center gap-x-4 gap-y-2 py-1">
              <p class="text-[13.5px]/5">
                {gettext("Editing version %{number}.", number: @base.number)}
                <span :if={@dirty} id="type-dirty" class="badge badge-sm badge-warning ml-2">
                  {gettext("Unsaved changes")}
                </span>
              </p>
              <div class="flex flex-wrap gap-2">
                <.button
                  id="type-save"
                  variant="primary"
                  phx-click="save"
                  data-draft={to_string(@dirty)}
                  disabled={!@dirty}
                >
                  {gettext("Save")}
                </.button>
                <.button
                  id="type-discard"
                  variant="ghost"
                  phx-click="discard"
                  data-draft={to_string(@dirty)}
                  disabled={!@dirty}
                >
                  {gettext("Discard changes")}
                </.button>
              </div>
              <p :if={@save_note} id="type-save-note" class="text-[13px]/5 text-error">
                {@save_note}
              </p>
            </div>
          </div>
          <div
            :if={@notice != nil or Editor.banner(assigns) != []}
            class={["grid gap-3", @tab == :stages && "py-4"]}
          >
            <.notice :if={@notice} kind={:success}>
              <span id="type-notice">{@notice}</span>
            </.notice>
            <.notice :if={Editor.banner(assigns) != []} kind={:error}>
              <span :for={error <- Editor.banner(assigns)} class="block" data-save-error>{error}</span>
            </.notice>
          </div>

          <%!-- The box takes the rest of the window (`.q-canvas-fill`), with no gap under the
          tabs. The inspector sits beside the canvas from 1328 px (from 1024 px in Focus and
          Full screen) and under it below that. --%>
          <div :if={@tab == :stages} id="type-editor" class="q-canvas-fill">
            <Canvas.canvas
              id="type-canvas"
              document={@draft}
              mode={:edit}
              selected={@selected}
              alerts={canvas_alerts(assigns)}
              marks={@declared}
            />
            <div class="q-canvas-side">
              <Inspector.stage_panel
                :if={@stage}
                stage={@stage}
                doc={@draft}
                may={true}
                named={false}
                last={length(Draft.stages(@draft)) == 1}
                stages={Draft.stages(@draft)}
                declared={@declared}
                names={@workflow_names}
                types={@types}
                members={[]}
                people={%{}}
                stage_errors={@stage_errors}
                rounds_errors={@rounds_errors}
                workflow_errors={@workflow_errors}
                refused_machines={@refused_machines}
                problems={@problems}
                machine={@draft["machine"]}
                machine_types={@machine_types}
                marks={@declared}
                harness={:qory}
              />
            </div>
          </div>

          <div :if={@tab == :details} id="type-details" class="grid gap-6">
            <p id="type-details-line" class="max-w-[45rem] text-[13.5px]/5 text-muted">
              {gettext(
                "New workspaces of this type start with these stages. Each save makes a new version; workspaces that exist keep their stages."
              )}
            </p>

            <.form
              for={%{}}
              as={:texts}
              id="type-texts-form"
              phx-change={draft_change("edit_texts")}
              novalidate
              class="grid max-w-[45rem] gap-1"
            >
              <.input
                id="type-name"
                name="texts[name]"
                value={@texts.name}
                label={gettext("Name")}
                maxlength={@limits.name}
                debounce={nil}
                phx-blur={JS.remove_attribute("phx-debounce")}
                errors={text_errors(@text_error, :name)}
                autocomplete="off"
              />
              <.input
                id="type-summary"
                name="texts[summary]"
                value={@texts.summary}
                label={gettext("Summary")}
                hint={
                  gettext(
                    "One or two sentences, on the card on New workspace and at the top of the type's page."
                  )
                }
                maxlength={@limits.summary}
                debounce={nil}
                phx-blur={JS.remove_attribute("phx-debounce")}
                errors={text_errors(@text_error, :summary)}
                autocomplete="off"
              />
              <.input
                id="type-description"
                type="textarea"
                name="texts[description]"
                value={@texts.description}
                label={gettext("How it works")}
                hint={
                  gettext(
                    "At most 80 words, on the type's page. A blank line starts a new paragraph."
                  )
                }
                maxlength={@limits.description}
                debounce={nil}
                phx-blur={JS.remove_attribute("phx-debounce")}
                rows="5"
                errors={text_errors(@text_error, :description)}
              />
            </.form>

            <.form
              for={%{}}
              as={:process}
              id="type-process-form"
              phx-change="edit_process"
              novalidate
              class="max-w-md"
            >
              <.input
                id="type-machine"
                name="process[machine]"
                type="select"
                value={@draft["machine"] || "default"}
                label={gettext("Default machine type")}
                options={MachineTypeWords.default_options(@machine_types, @draft["machine"])}
                aria-describedby="type-machine-hint"
              />
              <%!-- The hint has a link, which an input's hint cannot have. --%>
              <p id="type-machine-hint" class="mt-1.5 text-[12.5px]/[18px] text-muted">
                <.rich text={
                  rich_gettext(
                    "New workspaces of this type start with this default. Add machine types in %{place}.",
                    place:
                      {:link, ~p"/instance/machine-types",
                       gettext("Instance settings › Machine types")}
                  )
                } />
              </p>
            </.form>

            <section id="type-history" aria-labelledby="type-history-title" class="grid gap-2">
              <h2 id="type-history-title" class="text-[15px]/6 font-semibold">
                {gettext("History")}
              </h2>
              <ol class="grid gap-3">
                <li
                  :for={{version, older} <- with_older(@versions)}
                  id={"type-version-#{version.number}"}
                  class="grid gap-1"
                >
                  <p class="text-[13.5px]/5">
                    <span class="font-medium">
                      {gettext("Version %{number}", number: version.number)}
                    </span>
                    <span :if={version.number == hd(@versions).number} class="ml-2 badge badge-sm">
                      {gettext("Newest")}
                    </span>
                    <span class="ml-2 text-muted">{author_line(version)}</span>
                  </p>
                  <ul class="grid gap-0.5 text-[13px]/5 text-muted">
                    <li :for={line <- change_lines(older, version)}>{line}</li>
                  </ul>
                </li>
              </ol>
            </section>
          </div>
        </div>
      </.settings_page>
    </Layouts.app>
    """
  end

  # The line under a text that the save found too long.
  defp text_errors({text, line}, text), do: [line]
  defp text_errors(_error, _text), do: []

  defp too_long_line(:too_long, limit),
    do: gettext("Write at most %{number} characters.", number: limit)

  defp too_long_line(:too_many_words, limit),
    do: gettext("Write at most %{count} words.", count: limit)

  # A type's key in an element id: `qory.software` as `qory-software`.
  defp slug(type), do: String.replace(type, ~r/[^a-z0-9_-]/, "-")

  ## Words

  defp stale(number),
    do:
      gettext(
        "Version %{number} was saved after you opened this page. Copy your changes, then reload.",
        number: number
      )

  # The author of a version and its date: "Qory Apiary default" for a copy of the
  # release's default, else the short form of the admin's address (`ApiaryWeb.People`),
  # "Former member" for an account that is gone.
  defp author_line(%TypeTemplate{} = version) do
    who =
      cond do
        version.author -> People.short(People.email(version.author))
        version.release -> gettext("Qory Apiary default")
        true -> People.former_member()
      end

    gettext("%{person}, %{date}", person: who, date: Format.date(version.inserted_at))
  end

  # Each version with the version its save started from (`based_on`), or, for a copy of
  # the release's default, the version before it.
  defp with_older(versions) do
    by_number = Map.new(versions, &{&1.number, &1})

    for v <- versions,
        do: {v, Map.get(by_number, v.based_on || v.number - 1)}
  end

  defp change_lines(nil, _version), do: [gettext("The first version.")]

  defp change_lines(older, version) do
    stages =
      older.document
      |> Processes.diff(version.document)
      |> Enum.map(&Words.change(&1, older.document, version.document, %{}))

    texts =
      for text <- [:name, :summary, :description],
          Map.get(older, text) != Map.get(version, text),
          do: text_changed(text)

    case stages ++ texts do
      [] -> [gettext("No change.")]
      lines -> lines
    end
  end

  defp text_changed(:name), do: gettext("Changed the name.")
  defp text_changed(:summary), do: gettext("Changed the summary.")
  defp text_changed(:description), do: gettext("Changed How it works.")
end

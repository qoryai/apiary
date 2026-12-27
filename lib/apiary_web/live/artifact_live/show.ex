defmodule ApiaryWeb.ArtifactLive.Show do
  # A version of a work item's artifact, `/:org/:workspace/work/:number/artifacts/:version_id`,
  # under the feature `workflow_model`: its type and base view, its name, its number,
  # who made it (a run or a person), the stage it was made in, its note, its files with
  # their sizes and downloads, the view of its type's base view
  # (`ApiaryWeb.ArtifactComponents.view/1`), and the artifact's history, every version
  # newest first, each a link to its page. A version of `mockup` that a run pushed with a
  # `screens.json` is shown as a mockup of pages, "Mockup", in place of its type's
  # "Image" (`Load.mockup/2`), its frame and links with a token of the reader's for the
  # frame's address, the switch Show clickable areas and the reader's seen screens
  # (`ApiaryWeb.ArtifactLive.MockupViewer`); a version of pictures as its type.
  #
  # Every member who may read the work item reads it (`work_item.read`); a number, or a
  # version id, of no work item or version the reader may read is not found.
  #
  # **A player page.** A version of a `demo-video` or `screenshot` that is a scenario of the
  # work item's verification stage (`ApiaryWeb.WorkItemLive.VerifyTab.queue/4`, for the
  # version's take in) has, under its view, the scenario's title and steps, and, at the top
  # of the right column, the work item's scenarios as a queue, each a link to that
  # scenario's page. A film, in a scenario or not, has Cinema and Full screen beside its
  # Speed row; a scenario's pictures show one at a time (`picture-prev` and `picture-next`,
  # not in the address). A version in no scenario, or in several, as the one film of a
  # verification is, has no queue and no scenario section, and a set of pictures in none
  # stays a stack.
  #
  # **A change.** A version of a type the work item's process delivers, with a title, shows
  # the change it makes (`change/2`): the title as the page's title, a link to the change
  # once its destination gave an address, else "Not delivered yet", and its description as
  # Markdown. It shows none of its stored fields, no files, and no type or name.
  #
  # **Live.** The page listens on its work item's artifacts topic
  # (`Apiary.Artifacts.subscribe/2`) and reads the history and the queue again on
  # `{:artifact_pushed, work_item_id, version_id}`, while `work_item.read`, asked of the
  # reader as they are now, passes; once it fails, the page stops listening.
  #
  # The module reference leaves out this module of the `workflow_model` feature.
  @moduledoc false

  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :workflow_model
  on_mount {ApiaryWeb.Access, :"work_item.read"}

  alias Apiary.{Access, Artifacts, OutputVersions, Processes}
  alias ApiaryWeb.{ArtifactComponents, WorkItemComponents}
  alias ApiaryWeb.ArtifactLive.{Load, Markdown, MockupViewer}
  alias ApiaryWeb.WorkItemLive.VerifyTab

  @videos Apiary.Artifacts.Format.video_types()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:work_items}
      width="list"
    >
      <:crumb navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/work"}>
        {gettext("Work items")}
      </:crumb>
      <:crumb navigate={
        ~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/work/#{@number}"
      }>
        {gettext("Work item #%{number}", number: @number)}
      </:crumb>
      <:crumb>{@page_title}</:crumb>

      <.page_header id="artifact-header" title={@page_title}>
        <:description>
          {gettext("Version %{number} of this artifact, made on %{date}.",
            number: @version.number,
            date: Format.datetime(@version.inserted_at, zone: true)
          )}
        </:description>
      </.page_header>

      <div class="q-art-cols grid gap-8">
        <div class="q-art-main grid min-w-0 content-start gap-8">
          <%!-- A withdrawal has no file, so it has no view and no file list. --%>
          <p :if={@version.withdrawn} id="artifact-withdrawn" class="text-[13px]/5">
            {withdrew(@version.artifact, @version)}
          </p>
          <section :if={@change} id="artifact-change" class="grid gap-6">
            <p id="artifact-change-link" class="text-[13px]/5">
              <.external_link :if={external_url?(@change.url)} href={@change.url}>
                {String.replace(@change.url, ~r{\Ahttps?://}, "")}
              </.external_link>
              <span :if={!external_url?(@change.url)} class="text-muted">
                {gettext("Not delivered yet")}
              </span>
            </p>
            <WorkItemComponents.run_text
              :if={@change.text}
              id="artifact-change-text"
              value={%{text: @change.text}}
              key={:text}
              written
            />
          </section>
          <section
            :if={!@version.withdrawn and !@change}
            id="artifact-view-part"
            aria-labelledby="artifact-view-title"
            class="grid gap-3"
          >
            <div class="q-mockup-head">
              <h2 id="artifact-view-title" class="q-part-h">{Load.base_view(@view.base_view)}</h2>
              <ArtifactComponents.mockup_controls
                :if={@viewer}
                id={"artifact-view-#{@version.public_id}"}
                version_id={@version.public_id}
                areas={@viewer.areas}
              />
            </div>
            <ArtifactComponents.view
              id={"artifact-view-#{@version.public_id}"}
              type={@view}
              mockup={@viewer && @viewer.index}
              areas={!@viewer or @viewer.areas}
              seen={if @viewer, do: @viewer.seen, else: MapSet.new()}
              current={@viewer && @viewer.current}
              screen_path={
                @viewer &&
                  (&ArtifactComponents.mockup_path(
                     @current_scope,
                     @number,
                     @version.public_id,
                     @viewer.token,
                     &1
                   ))
              }
              version={@version}
              content={@content}
              shown={@shown}
              path={&ArtifactComponents.file_path(@current_scope, @number, @version.public_id, &1)}
              script={~p"/assets/js/mermaid.js"}
              player={player(@view.base_view, @scenario, @pictures, @picture)}
            />
          </section>

          <div :if={!@version.withdrawn} class="q-art-rest grid gap-8">
            <section
              :if={@scenario}
              id="artifact-scenario"
              aria-labelledby="artifact-scenario-title"
              class="grid gap-3"
            >
              <h2 id="artifact-scenario-title" class="q-part-h">
                <span><.rich text={VerifyTab.scenario_title(@scenario)} /></span>
              </h2>
              <ul :if={@scenario.steps != []} class="grid gap-2 text-[13px]/5">
                <li :for={{step, i} <- Enum.with_index(@scenario.steps, 1)} class="grid gap-0.5">
                  <span><.rich text={VerifyTab.step_title(i, step)} /></span>
                  <span :if={step.expected} class="text-[12.5px]/5 text-muted">
                    <.rich text={
                      rich_gettext("Expected: %{result}", result: Markdown.inline(step.expected))
                    } />
                  </span>
                </li>
              </ul>
            </section>

            <section
              :if={!@change}
              id="artifact-files-part"
              aria-labelledby="artifact-files-title"
              class="grid gap-3"
            >
              <h2 id="artifact-files-title" class="q-part-h">
                {gettext("Files")}
                <span class="q-part-n">{Format.number(length(@version.files))}</span>
              </h2>
              <ArtifactComponents.files
                id="artifact-files"
                files={@version.files}
                path={&ArtifactComponents.file_path(@current_scope, @number, @version.public_id, &1)}
              />
            </section>
          </div>
        </div>

        <aside class="grid content-start gap-8">
          <section
            :if={@scenario}
            id="artifact-queue"
            aria-labelledby="artifact-queue-title"
            class="grid gap-3"
          >
            <h2 id="artifact-queue-title" class="q-part-h">
              {gettext("Scenarios")}
              <span class="q-part-n">
                {gettext("%{number} of %{total}", number: @place, total: length(@queue))}
              </span>
            </h2>
            <ol class="grid gap-1">
              <.queue_item
                :for={entry <- @queue}
                entry={entry}
                current={entry.version.id == @version.id}
                scope={@current_scope}
                number={@number}
              />
            </ol>
          </section>

          <section id="artifact-details" aria-labelledby="artifact-details-title" class="grid gap-3">
            <h2 id="artifact-details-title" class="q-part-h">{gettext("Details")}</h2>
            <dl class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 gap-y-1.5 text-[13px]/5">
              <%!-- A change shows no type or name: its title says what it is. --%>
              <%= if !@change do %>
                <dt class="text-muted">{gettext("Type")}</dt>
                <dd id="artifact-type">
                  {@version.artifact.type}
                  <span class="text-muted">· {Load.base_view(@view.base_view)}</span>
                </dd>
                <dt class="text-muted">{gettext("Name")}</dt>
                <dd id="artifact-name" class="break-all">{@version.artifact.name}</dd>
              <% end %>
              <dt class="text-muted">{gettext("Version")}</dt>
              <dd id="artifact-number" class="tabular-nums">{@version.number}</dd>
              <dt class="text-muted">{gettext("Made by")}</dt>
              <dd id="artifact-writer" class="break-all">
                <ArtifactComponents.made_by version={@version} scope={@current_scope} />
              </dd>
              <dt class="text-muted">{gettext("Stage")}</dt>
              <dd id="artifact-stage">{@stage || gettext("None")}</dd>
              <dt class="text-muted">{gettext("Note")}</dt>
              <%!-- A run's note is Markdown; a person's shows as written. --%>
              <dd :if={@note && @version.writer == :run} id="artifact-note">
                <WorkItemComponents.run_text value={%{text: @note}} key={:text} />
              </dd>
              <dd
                :if={!(@note && @version.writer == :run)}
                id="artifact-note"
                class="whitespace-pre-wrap break-words"
                phx-no-format
              >{@note || gettext("None")}</dd>
            </dl>
          </section>

          <section id="artifact-history" aria-labelledby="artifact-history-title" class="grid gap-3">
            <h2 id="artifact-history-title" class="q-part-h">
              {gettext("History")}
              <span class="q-part-n">{Format.number(length(@history))}</span>
            </h2>
            <ol class="grid gap-2 text-[13px]/5">
              <li :for={version <- @history} id={"artifact-history-#{version.public_id}"} class="grid">
                <.link
                  navigate={
                    ArtifactComponents.version_path(@current_scope, @number, version.public_id)
                  }
                  aria-current={version.id == @version.id && "page"}
                  class={[
                    "font-medium",
                    version.id == @version.id && "text-base-content",
                    version.id != @version.id && "text-accent"
                  ]}
                >
                  <%= if version.withdrawn do %>
                    {withdrew(@version.artifact, version)}
                  <% else %>
                    {gettext("Version %{number}", number: version.number)}
                  <% end %>
                </.link>
                <span class="text-[12.5px] text-muted">
                  <ArtifactComponents.made_by version={version} scope={@current_scope} />
                  · {Format.datetime(version.inserted_at)}
                </span>
              </li>
            </ol>
          </section>
        </aside>
      </div>
    </Layouts.app>
    """
  end

  attr :entry, :map, required: true, doc: "a scenario of `VerifyTab.queue/4`"
  attr :current, :boolean, required: true
  attr :scope, :any, required: true
  attr :number, :integer, required: true

  # A scenario of the queue: its first picture or the film's first frame, its title, and
  # "Demo video · 0:10" or "3 pictures". The `QueueMedia` hook fills the film's length from
  # the thumbnail's metadata, as no length is stored.
  defp queue_item(assigns) do
    %{entry: entry, scope: scope, number: number} = assigns
    pictures = if entry.kind == :pictures, do: VerifyTab.pictures(entry), else: []
    film = Enum.find(entry.version.files, &(&1.content_type in @videos))
    src = &ArtifactComponents.file_path(scope, number, entry.version.public_id, &1)

    assigns =
      assign(assigns,
        path: ArtifactComponents.version_path(scope, number, entry.version.public_id),
        film: film && src.(film),
        picture:
          case pictures do
            [{file, _step, _i} | _more] -> src.(file)
            [] -> nil
          end,
        pictures: length(pictures)
      )

    ~H"""
    <li id={"artifact-queue-item-#{@entry.key}"} phx-hook="QueueMedia">
      <.link
        navigate={@path}
        aria-current={@current && "page"}
        class={["flex gap-3 rounded-field p-2", @current && "bg-base-200"]}
      >
        <video
          :if={@film}
          src={@film <> "#t=0.1"}
          muted
          playsinline
          preload="metadata"
          tabindex="-1"
          aria-hidden="true"
          class="h-14 w-24 shrink-0 rounded-field border border-base-300 bg-black object-contain"
        ></video>
        <img
          :if={@picture}
          src={@picture}
          alt=""
          loading="lazy"
          class="h-14 w-24 shrink-0 rounded-field border border-base-300 bg-base-200 object-contain"
        />
        <span
          :if={!@film and !@picture}
          class="h-14 w-24 shrink-0 rounded-field border border-base-300 bg-base-200"
        ></span>
        <span class="grid min-w-0 content-start gap-0.5">
          <span class={["text-[13px]/5", @current && "font-medium"]}>
            <.rich text={VerifyTab.scenario_title(@entry)} />
          </span>
          <span
            :if={@entry.kind == :film}
            data-length={gettext("Demo video · %{length}", length: "%{length}")}
            class="text-[12.5px]/5 text-muted"
          >
            {gettext("Video")}
          </span>
          <span :if={@entry.kind == :pictures} class="text-[12.5px]/5 text-muted">
            {ngettext("%{number} picture", "%{number} pictures", @pictures,
              number: Format.number(@pictures)
            )}
          </span>
        </span>
      </.link>
    </li>
    """
  end

  # A withdrawal in words: "Withdrew demo video scenario-2 (version 3)", the artifact in its
  # plain form (`ArtifactComponents.plain_name/2`).
  defp withdrew(artifact, version) do
    gettext("Withdrew %{artifact} (version %{number})",
      artifact: ArtifactComponents.plain_name(artifact.type, artifact.name),
      number: version.number
    )
  end

  @impl true
  def mount(%{"number" => number, "version_id" => version_id}, session, socket) do
    scope = socket.assigns.current_scope

    with %{} = work_item <- Load.work_item(scope, number),
         %{} = version <- Load.version(work_item, version_id) do
      # The sessions of its run, for the round its writer shows (`ArtifactComponents.writer/2`).
      version = Artifacts.with_sessions(version)
      if connected?(socket), do: Artifacts.subscribe(scope, work_item)
      type = Artifacts.version_type(version, Load.type(work_item, version.artifact.type))
      mockup = Load.mockup(type, version)
      change = change(work_item, version)

      {:ok,
       socket
       |> assign(
         work_item: work_item,
         number: work_item.number,
         version: version,
         type: type,
         view: if(mockup, do: %{type | base_view: :mockup}, else: type),
         viewer:
           with(
             {:ok, index} <- mockup,
             do:
               MockupViewer.new(
                 socket,
                 scope,
                 MockupViewer.session(socket, session),
                 work_item,
                 version,
                 index
               )
           ),
         shown: nil,
         content:
           if(connected?(socket) and !change,
             do: Load.content(scope, type, version),
             else: :pending
           ),
         change: change,
         stage: Load.stage_name(work_item, version.stage_id),
         note: Apiary.ExternalText.present_lines(version.note),
         page_title:
           (change && change.title) || ArtifactComponents.title(version.artifact, version)
       )
       |> assign(:reads, %{})
       |> load_history()
       |> load_queue()}
    else
      _not_found -> raise ApiaryWeb.NotFound
    end
  end

  # The change that a version of a type the work item's process delivers makes
  # (`OutputVersions.change/3`), which the page shows in place of its stored fields, its
  # files, its type and its name; nil for a withdrawal, any other version, a version with
  # no title, and one whose file cannot be read. Both mounts read the file, so the page's
  # first render shows the change too.
  defp change(_work_item, %{withdrawn: true}), do: nil

  defp change(work_item, version) do
    type = version.artifact.type
    {delivered, _cache} = OutputVersions.types_cached(work_item, %{})

    with true <- type in delivered,
         %{} = content <- Apiary.Stages.Artifacts.read_json(version),
         %{title: title} = change when is_binary(title) <-
           OutputVersions.change(version, type, content) do
      change
    else
      _none -> nil
    end
  end

  # The scenarios of the verification stage that the version's film or pictures belong
  # to (`VerifyTab.queue/4`), for the version's take in, and `scenario`, the one whose
  # version this page shows, with its `place` in the queue. A version in no scenario (an
  # older one, a withdrawal, one of a cancelled run, another type), or in several, has
  # neither, so the page shows no queue.
  defp load_queue(socket) do
    %{work_item: work_item, version: version, reads: reads} = socket.assigns
    {queue, scenario, reads} = read_queue(work_item, version, reads)

    pictures =
      if scenario && scenario.kind == :pictures, do: VerifyTab.pictures(scenario), else: []

    picture = socket.assigns[:picture] || 1

    assign(socket,
      queue: queue,
      scenario: scenario,
      place: scenario && Enum.find_index(queue, &(&1.version.id == scenario.version.id)) + 1,
      pictures: pictures,
      picture: picture |> min(max(length(pictures), 1)) |> max(1),
      reads: reads
    )
  end

  # What `ArtifactComponents.view/1` takes as `player`: Cinema and Full screen for a
  # film, whether or not it is in a scenario; the pictures of a scenario, one at a time;
  # nothing for a page of another view, and for a set of pictures in no scenario, which
  # stays the stack of pictures.
  defp player(:video, _scenario, _pictures, _picture), do: %{}

  defp player(:image, %{kind: :pictures}, [_first | _more] = pictures, picture),
    do: %{pictures: pictures, picture: picture}

  defp player(_base_view, _scenario, _pictures, _picture), do: nil

  # The queue, the scenario of `version` in it, and `reads`, what the page read from the
  # store before (`VerifyTab.queue/5`). A version made at a stage with a `verification`
  # output is looked for in that stage's scenarios alone; a version made elsewhere, in
  # each such stage's in turn until one has it.
  defp read_queue(work_item, version, reads) do
    with true <- version.artifact.type in VerifyTab.media(),
         false <- version.withdrawn,
         %{take_in: take_in} <- version.run do
      artifacts = work_item |> Artifacts.list() |> Enum.reject(&Artifacts.withdrawn?/1)

      Enum.reduce_while(verify_stages(work_item, version), {[], nil, reads}, fn stage_id,
                                                                                {_q, _s, reads} ->
        {queue, reads} = VerifyTab.queue(work_item, artifacts, stage_id, take_in, reads)

        case Enum.filter(queue, &(&1.version.id == version.id)) do
          [scenario] -> {:halt, {queue, scenario, reads}}
          _none_or_several -> {:cont, {[], nil, reads}}
        end
      end)
    else
      _no_scenario -> {[], nil, reads}
    end
  end

  # The ids of the stages of the work item's process with a `verification` output: the
  # stage of the version where that is one, else each of them.
  defp verify_stages(work_item, version) do
    stages =
      for %{"id" => id, "outputs" => outputs} <-
            Processes.stages(Processes.version_for(work_item)),
          Enum.any?(outputs, &(&1["type"] == "verification")),
          do: id

    if version.stage_id in stages, do: [version.stage_id], else: stages
  end

  defp load_history(socket),
    do:
      assign(
        socket,
        :history,
        socket.assigns.version.artifact |> Artifacts.versions() |> Artifacts.with_sessions()
      )

  # Another file of a document version: rendered as the reader opens it, in place of the
  # one shown (`Load.content/4`). The file already shown is not rendered again. Only a
  # document of the version (`ArtifactComponents.documents/2`) is rendered.
  @impl true
  def handle_event("show-document", %{"file" => filename}, socket) do
    %{type: type, version: version, shown: shown} = socket.assigns
    documents = ArtifactComponents.documents(type, version)
    shown = shown || Enum.at(Enum.map(documents, & &1.filename), 0)

    if type.base_view == :document and filename != shown and
         Enum.any?(documents, &(&1.filename == filename)),
       do:
         {:noreply,
          assign(socket,
            shown: filename,
            content: Load.content(socket.assigns.current_scope, type, version, filename)
          )},
       else: {:noreply, socket}
  end

  def handle_event("show-document", _params, socket), do: {:noreply, socket}

  # The picture of a scenario's pictures that the player shows: not in the address, so a
  # reload shows the first. Previous at the first and Next at the last stay where they are.
  def handle_event("picture-prev", _params, socket), do: {:noreply, move_picture(socket, -1)}
  def handle_event("picture-next", _params, socket), do: {:noreply, move_picture(socket, 1)}

  # The switch Show clickable areas of the mockup's frame.
  def handle_event("mockup-areas", _params, %{assigns: %{viewer: %{} = viewer}} = socket),
    do: {:noreply, assign(socket, :viewer, MockupViewer.toggle(socket, viewer))}

  def handle_event("mockup-areas", _params, socket), do: {:noreply, socket}

  # The screen the frame shows, from the page itself after it was not connected.
  def handle_event("mockup-shown", %{"id" => id, "screen" => screen}, socket) do
    case socket.assigns.viewer do
      %{version: ^id} = viewer ->
        {:noreply, assign(socket, :viewer, MockupViewer.shown(viewer, screen))}

      _other ->
        {:noreply, socket}
    end
  end

  defp move_picture(%{assigns: %{picture: picture, pictures: pictures}} = socket, by),
    do: assign(socket, :picture, picture |> Kernel.+(by) |> min(length(pictures)) |> max(1))

  @impl true
  def handle_info({:artifact_pushed, work_item_id, _version_id}, socket) do
    %{work_item: work_item, current_scope: scope} = socket.assigns

    cond do
      work_item_id != work_item.public_id ->
        {:noreply, socket}

      Access.authorize(scope, :"work_item.read", work_item) == :ok ->
        {:noreply, socket |> load_history() |> load_queue()}

      # The reader can no longer read the work item: the page stops listening, and shows
      # the history it had.
      true ->
        Phoenix.PubSub.unsubscribe(Apiary.PubSub, Artifacts.topic(work_item))
        {:noreply, socket}
    end
  end

  # The reader opened a screen of the mockup in a frame (`Apiary.Artifacts.SeenScreens`).
  def handle_info(
        {:mockup_screen_opened, version_id, screen, window},
        %{assigns: %{viewer: %{version: version_id} = viewer}} = socket
      ),
      do: {:noreply, assign(socket, :viewer, MockupViewer.opened(viewer, screen, window))}

  def handle_info(_message, socket), do: {:noreply, socket}
end

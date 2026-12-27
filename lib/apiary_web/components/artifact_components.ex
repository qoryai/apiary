defmodule ApiaryWeb.ArtifactComponents do
  # The artifacts of a work item, as Qory Apiary shows them, under the feature
  # `workflow_model`: the plain list of a work item's artifacts (`list/1`), the view of a
  # version by its type's base view (`view/1`), and a version's files (`files/1`).
  #
  # Every artifact is untrusted data, written by a run or a person (`Apiary.Artifacts`). It
  # reaches a page only through these components: as text, which HEEx escapes; as the
  # Markdown of a document, rendered without raw HTML and sanitised
  # (`ApiaryWeb.ArtifactLive.Markdown`); or as a file the browser loads from the download
  # route (`ApiaryWeb.ArtifactFileController`), which serves every file as an attachment.
  # An SVG is never shown inline: it is a download.
  #
  # The module reference leaves out this module of the `workflow_model` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.Artifacts.{Artifact, ArtifactFile, Type, Version}
  alias Apiary.Runs.Run
  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.People
  alias ApiaryWeb.WorkItemComponents
  alias ApiaryWeb.WorkItemLive.VerifyTab

  # The content types an image view shows inline: raster formats only.
  @inline_images ~w(image/png image/jpeg image/gif image/webp)
  @videos Apiary.Artifacts.Format.video_types()
  @subtitles "text/vtt; charset=utf-8"

  # The most values a structured view shows; the file has the rest.
  @max_values 5000

  ## Paths

  @doc """
  version_path/3 is the address of a version's page: `scope`'s organisation and
  workspace, the work item's `number`, and the version's public id (`av_…`).
  """
  @spec version_path(Apiary.Accounts.Scope.t(), integer | String.t(), String.t()) :: String.t()
  def version_path(scope, number, version_id),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/artifacts/#{version_id}"

  @doc false
  # picture_path/4 is the address of the picture `file` on the page of its version
  # `version`: that page (`version_path/3`), at the picture (`view/1`). A page that shows a
  # scenario's pictures one at a time opens at the first.
  @spec picture_path(
          Apiary.Accounts.Scope.t(),
          integer | String.t(),
          Apiary.Artifacts.Version.t(),
          ArtifactFile.t()
        ) :: String.t()
  def picture_path(scope, number, version, file) do
    place = Enum.find_index(version.files, &(&1.filename == file.filename)) + 1
    "#{version_path(scope, number, version.public_id)}##{picture_id(place)}"
  end

  defp picture_id(place), do: "picture-#{place}"

  @doc """
  file_path/4 is the download address of `file`, a file of the version `version_id` of
  work item `number`. Its last segment is the filename, percent-encoded.
  """
  @spec file_path(Apiary.Accounts.Scope.t(), integer | String.t(), String.t(), ArtifactFile.t()) ::
          String.t()
  def file_path(scope, number, version_id, %ArtifactFile{filename: filename}) do
    ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/artifacts/#{version_id}/files/#{filename}"
  end

  @doc """
  mockup_path/5 is the address of the screen `screen_id` of a mockup of pages, the
  version `version_id` of work item `number`, which the version page's frame loads with
  `token` (`ApiaryWeb.ArtifactMockupController`): the screen's `<id>.html`, the address
  its pages' links resolve to.
  """
  @spec mockup_path(
          Apiary.Accounts.Scope.t(),
          integer | String.t(),
          String.t(),
          String.t(),
          String.t()
        ) :: String.t()
  def mockup_path(scope, number, version_id, token, screen_id) do
    ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/artifacts/#{version_id}/mockup/#{token}/#{screen_id <> ".html"}"
  end

  @doc """
  size/1 is a size in binary units, 1 KiB being 1,024 bytes: "812 B", "64 KiB", "1.5 MiB",
  "2 GiB". A whole number has no decimal, and a size that rounds up to 1,024 of its unit
  is shown in the next one. Machine types show their memory and disk this way, too.
  """
  @spec size(non_neg_integer) :: String.t()
  def size(bytes), do: size(bytes, false)

  @doc """
  file_size/1 is the size of a file in the Files rows of an artifact page, in the units of
  size/1 with one decimal from 1 KiB up: "812 B", "9.0 KiB", "1.5 MiB", "2.0 GiB".
  """
  @spec file_size(non_neg_integer) :: String.t()
  def file_size(bytes), do: size(bytes, true)

  defp size(bytes, _decimal?) when is_integer(bytes) and bytes < 1024,
    do: gettext("%{number} B", number: Format.number(bytes))

  defp size(bytes, decimal?) when is_integer(bytes),
    do: size(bytes, decimal?, [{1024, :kib}, {1_048_576, :mib}, {1_073_741_824, :gib}])

  defp size(bytes, decimal?, [{unit, name} | larger]) do
    # Tenths of the unit, a half rounded up.
    tenths = div(bytes * 10 + div(unit, 2), unit)

    if tenths >= 10_240 and larger != [] do
      size(bytes, decimal?, larger)
    else
      number =
        if rem(tenths, 10) == 0 and not decimal?,
          do: Format.number(div(tenths, 10)),
          else: Format.number(tenths / 10, digits: 1)

      case name do
        :kib -> gettext("%{number} KiB", number: number)
        :mib -> gettext("%{number} MiB", number: number)
        :gib -> gettext("%{number} GiB", number: number)
      end
    end
  end

  @doc """
  documents/2 is the files of `version` that its document view shows: of a `proposal`,
  its Markdown files (`text/markdown`), so an image, `sources.json` or `targets.json` of
  the version is
  never shown as a document; of any other type, every file.
  """
  @spec documents(Type.t(), Version.t()) :: [ArtifactFile.t()]
  def documents(%Type{name: "proposal"}, %Version{files: files}),
    do: Enum.filter(files, &markdown?/1)

  def documents(_type, %Version{files: files}), do: files

  defp markdown?(%ArtifactFile{content_type: type}),
    do: is_binary(type) and String.starts_with?(type, "text/markdown")

  ## The plain list

  @doc """
  list/1 is the plain list of a work item's artifacts: one row per artifact, with its
  type, its name where it is not `main`, its newest version's number, file count and
  writer, the check result where the caller passes one, and a link to the newest
  version's page. The newest version is the newest that counts
  (`Apiary.Artifacts.cancelled?/1`), where the artifact has one.

  For the work item page (`ApiaryWeb.WorkItemLive.Show`, piece W), under the feature
  `workflow_model`:

      <ApiaryWeb.ArtifactComponents.list
        id="work-item-artifact-list"
        artifacts={Apiary.Artifacts.list(work_item)}
        scope={@current_scope}
        number={work_item.number}
        checks={%{"demo-video" => :passed}}
      />

  Attributes:

    * `id`, required: the list's DOM id; each row's id is `<id>-<artifact public id>`.
    * `artifacts`, required: `Apiary.Artifacts.list/1`, each artifact with its versions,
      newest first, their files, and their `user` and `run` where the version has one,
      as `Apiary.Artifacts.list/1` reads them. For the round of a version of a shared run,
      `Apiary.Artifacts.with_sessions/1` reads the sessions of its run and sets the run's
      `loop`, whether its stage's sequence has a loop, in addition.
    * `scope` and `number`: the reader's scope and the work item's number, for the links
      to each version's page. Without both, the rows have no links.
    * `checks`: a map from a type's name to `:passed`, `:missing` or `:not_checked`, the
      Exists check of the stage's output of that type (piece R's `Apiary.Stages.status/1`,
      `outputs`). A type with no entry shows no check.
    * `round`: whether a run's writer shows its round (`writer/2`); false in the Explore
      tab's fold at the Explore stage, true elsewhere.
    * `label`: a function of an artifact and the version its row shows to the row's
      words, in place of `title/2`; nil for `title/2`.
    * `source`: whether each row has the line of its file count and writer; false in an
      output frame, as the work item's Artifacts list has it. With false, a version that
      does not count still has its mark, "cancelled, not counted" or "not pushed, not
      counted".
  """
  attr :id, :string, required: true
  attr :artifacts, :list, required: true
  attr :scope, :any, default: nil
  attr :number, :any, default: nil
  attr :checks, :map, default: %{}
  attr :round, :boolean, default: true
  attr :label, :any, default: nil
  attr :source, :boolean, default: true

  def list(assigns) do
    assigns = assign(assigns, :links?, assigns.scope != nil and assigns.number != nil)

    ~H"""
    <div id={@id} class="q-artifact-list">
      <p :if={@artifacts == []} id={"#{@id}-empty"} class="text-[13px]/5 text-muted">
        {gettext("No artifacts yet.")}
      </p>
      <ul :if={@artifacts != []} class="grid gap-2">
        <li
          :for={artifact <- @artifacts}
          :if={newest = newest(artifact)}
          id={"#{@id}-#{artifact.public_id}"}
          class={[
            "grid gap-0.5 border-b border-base-300 pb-2 last:border-b-0",
            !@source && "last:pb-0"
          ]}
        >
          <div class="flex flex-wrap items-baseline gap-x-2">
            <.link
              :if={@links?}
              navigate={version_path(@scope, @number, newest.public_id)}
              class="font-medium text-accent"
            >
              {row_title(@label, artifact, newest)}
            </.link>
            <span :if={!@links?} class="font-medium">{row_title(@label, artifact, newest)}</span>
            <.check_word :if={check = Map.get(@checks, artifact.type)} check={check} />
          </div>
          <span :if={@source} class="text-[12.5px]/5 text-muted">
            {ngettext("%{number} file", "%{number} files", length(newest.files),
              number: Format.number(length(newest.files))
            )} · <.made_by version={newest} scope={@scope} round={@round} />
          </span>
          <span :if={mark = !@source && uncounted_mark(newest)} class="text-[12.5px]/5 text-muted">
            {mark}
          </span>
        </li>
      </ul>
    </div>
    """
  end

  attr :check, :atom, required: true

  defp check_word(%{check: :passed} = assigns) do
    ~H"""
    <span class="text-[12.5px] text-success">{gettext("Check passed")}</span>
    """
  end

  defp check_word(%{check: :missing} = assigns) do
    ~H"""
    <.state_word hot class="text-[12.5px]">{gettext("Check failed")}</.state_word>
    """
  end

  defp check_word(%{check: :not_checked} = assigns) do
    ~H"""
    <span class="text-[12.5px] text-muted">{gettext("Not checked in this version")}</span>
    """
  end

  defp check_word(assigns), do: ~H""

  defp row_title(nil, artifact, version), do: title(artifact, version)

  defp row_title(label, artifact, version) when is_function(label, 2),
    do: label.(artifact, version)

  # The version a row shows: the newest that counts (`Apiary.Artifacts.cancelled?/1`),
  # else, where no version counts, the newest, marked as not counted (`writer/2`).
  defp newest(%Artifact{versions: [newest | _older]} = artifact),
    do: Apiary.Artifacts.newest_counted(artifact) || newest

  defp newest(_artifact), do: nil

  @doc """
  title/2 is an artifact's words in a list or a heading: its type and its name, as
  `plain_name/2` has them, and the version's number, such as "demo video v2" or "mockup
  checkout v1".
  """
  @spec title(Artifact.t(), Version.t()) :: String.t()
  def title(%Artifact{type: type, name: name}, %Version{number: number}),
    do: gettext("%{type} v%{number}", type: plain_name(type, name), number: number)

  @doc """
  plain_name/2 is an artifact's type and name in today's plain form, where a member reads
  a type id: the type with a space for each "-", then the name unless it is `main` or nil,
  such as "demo video scenario-2".
  """
  @spec plain_name(String.t(), String.t() | nil) :: String.t()
  def plain_name(type, name) when name in [nil, "main"], do: String.replace(type, "-", " ")
  def plain_name(type, name), do: String.replace(type, "-", " ") <> " " <> name

  @doc """
  writer/2 is who made a version, in words: a person's email address, "Former member" for an
  account that is gone; "Qory Apiary" for one it wrote itself; for a run, "Run" and the number of the run its claim registered
  (`Apiary.Runs.Run`), and the round where the run of the queue has one and `round` is
  true, such as "Run 14 · round 2" or "Run 14". For a run of a stage with `shared_run: true`
  the round is that of the loop session that wrote the version: the newest of the run's
  sessions written before the version, which `Apiary.Artifacts.with_sessions/1` reads. A
  run whose stage is known to have no loop in its sequence is round 1; a version outside
  the loop of a stage that has one, or of a stage not known to have none, has no round.
  "A run" where no run is registered or read. The Explore tab passes `round` false:
  inside a work item, its runs count by attempt. A version that does not count
  (`Apiary.Artifacts.cancelled?/1`) has its round, whatever `round`, and after them
  "cancelled, not counted" where a member cancelled the run, else "not pushed, not
  counted", as the run's push failed: "Run 14 · round 2 · cancelled, not counted".
  """
  @spec writer(Version.t(), boolean) :: String.t()
  def writer(version, round \\ true) do
    if Apiary.Artifacts.cancelled?(version),
      do: version |> run_writer(true) |> not_counted(not_pushed?(version)),
      else: run_writer(version, round)
  end

  @doc """
  uncounted_mark/1 is the mark of a version that does not count
  (`Apiary.Artifacts.cancelled?/1`), "cancelled, not counted" or "not pushed, not counted"
  as `writer/2` has it, without the run; nil for a version that counts.
  """
  @spec uncounted_mark(Version.t()) :: String.t() | nil
  def uncounted_mark(version) do
    if Apiary.Artifacts.cancelled?(version), do: not_counted_mark(not_pushed?(version))
  end

  defp not_pushed?(%{run: %{run: run}}), do: not Run.cancel_requested?(run)

  defp run_writer(%Version{writer: :person, user: %Apiary.Accounts.User{} = user}, _round),
    do: People.email(user)

  defp run_writer(%Version{writer: :person}, _round), do: People.former_member()

  defp run_writer(%Version{writer: :apiary}, _round), do: gettext("Qory Apiary")

  defp run_writer(%Version{writer: :run, run: %{run: %Run{number: number}}} = version, true),
    do: run_words(number, version_round(version))

  defp run_writer(%Version{writer: :run, run: %{run: %Run{number: number}}}, _round),
    do: run_words(number, nil)

  defp run_writer(%Version{writer: :run}, _round), do: run_words(nil, nil)

  # The round of a run's version: with `shared_run: true`, that of the newest session
  # written before it, if that session is in a loop; else 1 where the stage's sequence is
  # known to have no loop (`loop` false), none where it has one or `loop` is nil. Any other
  # run has the round of its run of the queue.
  defp version_round(%Version{run: %{sessions: [_ | _] = sessions}} = version) do
    session =
      sessions
      |> Enum.filter(&(DateTime.compare(&1.inserted_at, version.inserted_at) != :gt))
      |> List.last()

    cond do
      session && is_integer(session.loop_entry) -> session.round
      version.run.loop == false -> 1
      true -> nil
    end
  end

  defp version_round(%Version{run: %{round: round}}), do: round

  # The run that made a version: its number, and its round where it has one.
  defp run_words(number, round) when is_integer(number) and is_integer(round),
    do: gettext("Run %{run} · round %{round}", run: number, round: Format.number(round))

  defp run_words(number, _round) when is_integer(number), do: gettext("Run %{run}", run: number)
  defp run_words(_number, _round), do: gettext("A run")

  @doc """
  pushed_not_counted/2 is `words`, a version a run pushed as its run's page lists it, with
  the run and its round and "cancelled, not counted" after them when the version does not
  count, or "not pushed, not counted" where that is as the run's push failed
  (`version`'s `cancelled`, `not_pushed`, `run_number` and `round`, as
  `Apiary.Runs.Preparation` reads them): "proposal/main version 1 · Run 12 · round 2 ·
  cancelled, not counted".
  """
  @spec pushed_not_counted(String.t(), map) :: String.t()
  def pushed_not_counted(words, %{cancelled: true} = version),
    do:
      gettext("%{version} · %{writer}",
        version: words,
        writer:
          not_counted(
            run_words(version[:run_number], version[:round]),
            version[:not_pushed] == true
          )
      )

  def pushed_not_counted(words, _version), do: words

  # The run that made a version that does not count, and the version's mark.
  defp not_counted(writer, not_pushed?), do: writer <> " · " <> not_counted_mark(not_pushed?)

  # The mark of a version that does not count: a member cancelled the run that made it, or,
  # with true, the run's push failed.
  defp not_counted_mark(true), do: gettext("not pushed, not counted")
  defp not_counted_mark(false), do: gettext("cancelled, not counted")

  @doc """
  made_by/1 is who made a version (`writer/2`, with its round where `round` is true); for
  a run, a link to the run's page where `scope` is given, a run is registered, and the
  reader may read the workspace's runs (`run.read`, `Apiary.Access.can?/3`); else its
  words.
  """
  attr :version, Version, required: true
  attr :scope, :any, default: nil
  attr :round, :boolean, default: true

  def made_by(
        %{version: %Version{writer: :run, run: %{run: %Run{number: number}}}, scope: %{}} =
          assigns
      )
      when is_integer(number) do
    assigns =
      assign(
        assigns,
        :link?,
        # A work item moves with its artifacts and its runs stay: a number in this address
        # would be another run's, of the workspace the reader is in.
        assigns.version.run.workspace_id == assigns.scope.workspace.id and
          Apiary.Access.can?(assigns.scope, :"run.read", assigns.scope.workspace)
      )

    ~H"""
    <span :if={!@link?}>{writer(@version, @round)}</span>
    <.link
      :if={@link?}
      navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/runs/#{@version.run.run}"}
      class="text-accent"
    >
      {writer(@version, @round)}
    </.link>
    """
  end

  def made_by(assigns), do: ~H"{writer(@version, @round)}"

  ## A version's files

  @doc """
  files/1 is a version's files, each with its size and a link that downloads it. `path`
  is a function from a file to its download address (`file_path/4`).
  """
  attr :id, :string, required: true
  attr :files, :list, required: true
  attr :path, :any, required: true

  def files(assigns) do
    ~H"""
    <ul id={@id} class="grid gap-1.5">
      <li
        :for={{file, index} <- Enum.with_index(@files)}
        id={"#{@id}-#{index}"}
        class="flex flex-wrap items-baseline gap-x-2"
      >
        <a href={@path.(file)} download={file.filename} class="font-medium text-accent break-all">
          {file.filename}
        </a>
        <span class="text-[12.5px] text-muted tabular-nums">{file_size(file.size)}</span>
      </li>
    </ul>
    """
  end

  ## The views

  @doc """
  view/1 is a version shown by its type's base view:

    * document: the Markdown file `shown` of the version's documents (`documents/2`),
      the first unless given, rendered (`ApiaryWeb.ArtifactLive.Markdown`), with Mermaid
      diagrams drawn in the browser (`assets/js/hooks/mermaid.js`); with more than one
      document, a list of them above it, each other document a button that sends
      `show-document` with its filename;
    * image: PNG, JPEG, GIF and WebP inline from the download address; an SVG as a
      download only;
    * video: each MP4 or WebM file with the controls, the version's WebVTT files as its
      captions;
    * file: the downloads;
    * mockup, a version of `mockup` a run pushed with a `screens.json`: the screen
      `current` (the start screen unless given) in a frame, `<iframe sandbox>` with no
      token, so its page runs no script, has an opaque origin and sends no form; and
      beside the frame "N screens · N of M seen" and the numbered list of the screens, in
      the order of `screens.json`, each title a link that opens its screen in the frame,
      by the frame's name, with no script; the start screen has "Start screen" after its
      title, a screen in `seen` a check mark, and `current` is marked the current one.
      Its controls, Show clickable areas and Full screen, are `mockup_controls/1`, in
      the header of the page or frame the view sits in. `mockup` is the screens (`ApiaryWeb.ArtifactLive.Load.mockup/2`),
      `screen_path` a function from a screen's id to its address (`mockup_path/5`), whose
      token shows the clickable areas where `areas` is true. The frame's id differs with the
      version and `areas`, so another version loads in the frame, and turning the switch
      loads the frame again, at `current`. On a page that takes comments, where `commenting`
      is not nil, the frame has the comment layer in place of the areas while it is true, its
      id stays, and turning a switch loads nothing: the `MockupFullScreen` hook changes the
      fragment of the frame's address, which it knows from `frame_shown`
      (`ApiaryWeb.ArtifactLive.MockupViewer`). Full screen
      (the `MockupFullScreen` hook, `assets/js/hooks/mockup_full_screen.js`) lays the
      `<figure>` over the whole page, in the browser's window: the list stays beside the
      frame, under Leave full screen and the switches. An element of the page with
      `data-mockup-beside`, such as a card, stays in sight at the right of the frame, in a
      window at least 1007px wide, and the other children of its parent do not show.

      The slot `spot` is the field of a comment, over the frame at `x` and `y`, the click's
      place in the frame's window (`t:ApiaryWeb.ArtifactMockupController.spot/0`). The
      `MockupSpot` hook (`assets/js/hooks/mockup_spot.js`) puts it under the click, or over it
      where there is no room, inside the window; it moves the focus to the slot's
      `[autofocus]`, else its first field, and Escape clicks the slot's `[data-cancel]`.
      The frame takes no pointer while the slot is there. A new `id` for each click makes the
      field a new one;
    * structured: the JSON document as a table, nested objects and lists as nested
      rows, each member under its title in the type's JSON Schema or its name in words,
      every value as text, and what a run wrote in a `questions` document is
      Markdown, as on Explore's tab: a question, its `context`, and an `explanation`, a
      `proposal` and a `reason`.

  `player` is `nil` where the page is no player page: the run page, with no controls. A
  player page passes a map: with a video view, `%{}` gives the first film Cinema and Full
  screen in the line of its Speed row (the `ArtifactPlayer` hook, `<figure>` is the
  full-screen box); with an image view, `%{pictures: pictures, picture: number}`, the
  scenario's pictures (`ApiaryWeb.WorkItemLive.VerifyTab.pictures/1`) and the number of the
  one shown, shows that one picture large with Previous picture and Next picture
  (`picture-prev` and `picture-next`), its step and its file name under it.

  `content` is what the page read of the files, a map from filename: for a document,
  `{:markdown, rendered}` (`ApiaryWeb.ArtifactLive.Markdown.render/3`) or `:too_large`;
  for a structured view, `{:json, value}` or `:unreadable`. `:pending`, before the page
  has read them, shows the document and structured views empty. `path` is a function from a file to its download address. `script` is
  the address of the Mermaid bundle.
  """
  attr :id, :string, required: true
  attr :type, Type, required: true
  attr :version, Version, required: true
  attr :content, :any, default: %{}
  attr :shown, :string, default: nil
  attr :path, :any, required: true
  attr :script, :string, default: nil
  attr :mockup, :map, default: nil
  attr :screen_path, :any, default: nil
  attr :areas, :boolean, default: true
  attr :seen, :any, default: MapSet.new()
  attr :current, :string, default: nil

  attr :commenting, :boolean,
    default: nil,
    doc: "whether the person comments on the mockup; nil for no switch Comment"

  attr :frame_shown, :map,
    default: nil,
    doc: "the address, the mode and the load of the screen in the frame (`MockupViewer`)"

  attr :player, :map, default: nil

  slot :spot, doc: "the comment's field, over a mockup's frame at the click" do
    attr :id, :string, required: true
    attr :x, :integer, doc: "the click's place in the frame's window, nil for none"
    attr :y, :integer
  end

  # Before the page has read the files, the view is an empty block of another id: the
  # document's block is left alone by later patches (`phx-update="ignore"`, so the
  # Mermaid hook keeps its drawings), and a browser would keep the empty block's children
  # were its id the same.
  def view(%{type: %Type{base_view: :document}, content: :pending} = assigns),
    do: ~H|<div id={"#{@id}-pending"} class="min-h-6"></div>|

  def view(%{type: %Type{base_view: :document}} = assigns) do
    files = documents(assigns.type, assigns.version)
    index = Enum.find_index(files, &(&1.filename == assigns.shown)) || 0
    assigns = assign(assigns, files: files, index: index, file: Enum.at(files, index))

    ~H"""
    <div class="grid gap-4">
      <nav
        :if={length(@files) > 1}
        id={"#{@id}-documents"}
        aria-label={gettext("Documents of this version")}
      >
        <ul class="flex flex-wrap gap-x-4 gap-y-1 text-[13px]/5">
          <li :for={{file, at} <- Enum.with_index(@files)}>
            <span :if={at == @index} class="font-medium break-all" aria-current="true">
              {file.filename}
            </span>
            <.button
              :if={at != @index}
              type="button"
              variant="link"
              phx-click="show-document"
              phx-value-file={file.filename}
              class="break-all"
            >
              {file.filename}
            </.button>
          </li>
        </ul>
      </nav>
      <div
        :if={@file}
        id={"#{@id}-#{@index}"}
        class="grid gap-6"
        phx-hook="Mermaid"
        phx-update="ignore"
        data-script={@script}
        data-alt={gettext("Diagram")}
        data-source={gettext("Diagram source")}
        data-not-drawn={gettext("Qory Apiary does not draw this diagram, so it is shown as written.")}
        data-failed={gettext("This diagram has an error, so it is shown as written.")}
      >
        <section class="grid gap-2" aria-label={@file.filename}>
          <.document
            id={"#{@id}-#{@index}"}
            text={content(@content, @file)}
            file={@file}
            path={@path}
            proposal={@type.name == "proposal"}
          />
        </section>
      </div>
    </div>
    """
  end

  def view(
        %{type: %Type{base_view: :mockup}, mockup: %{start: start, screens: screens}} = assigns
      ) do
    seen = Enum.count(screens, &MapSet.member?(assigns.seen, &1.id))
    total = length(screens)

    assigns =
      assign(assigns,
        frame: "#{assigns.id}-frame-#{assigns.version.public_id}#{frame_kind(assigns)}",
        mode: if(assigns.commenting != nil, do: mode(assigns)),
        query: if(assigns.commenting, do: "?mode=comment"),
        current: assigns.current || start,
        screens_line:
          ngettext("%{count} screen", "%{count} screens", total,
            count: ApiaryWeb.Format.number(total)
          ),
        seen_line:
          ngettext("%{seen} of %{count} seen", "%{seen} of %{count} seen", total,
            seen: ApiaryWeb.Format.number(seen),
            count: ApiaryWeb.Format.number(total)
          )
      )

    ~H"""
    <div id={@id} class="grid gap-3">
      <figure
        id={"#{@id}-figure"}
        class="q-mockup"
        aria-label={gettext("Mockup")}
        tabindex="-1"
        phx-hook="MockupFullScreen"
        data-version={@version.public_id}
        data-mode={@mode}
        data-shown={@mode && @frame_shown && @frame_shown.address}
        data-shown-mode={@mode && @frame_shown && @frame_shown.mode}
        data-shown-load={@mode && @frame_shown && @frame_shown.load}
        phx-mounted={JS.ignore_attributes(["data-full", "role", "aria-modal"])}
      >
        <div class="q-mockup-side">
          <div id={"#{@id}-full-controls"} class="q-mockup-full-controls">
            <.button type="button" size="xs" data-leave class={size_class()}>
              <.icon name="hero-arrows-pointing-in-micro" class="size-4 shrink-0" />
              <span>{gettext("Leave full screen")}</span>
            </.button>
            <.comment_switch
              :if={@commenting != nil}
              id={"#{@id}-full-comment"}
              version_id={@version.public_id}
              commenting={@commenting}
            />
            <.areas_switch
              id={"#{@id}-full-areas"}
              version_id={@version.public_id}
              areas={@areas and !@commenting}
            />
          </div>
          <nav
            id={"#{@id}-screens"}
            aria-labelledby={"#{@id}-screens-title"}
            class="q-mockup-screens"
          >
            <h3 id={"#{@id}-screens-title"} class="q-mockup-screens-h">
              <span>{@screens_line}</span>
              <span aria-hidden="true">·</span>
              <span id={"#{@id}-seen"}>{@seen_line}</span>
            </h3>
            <ol>
              <li
                :for={screen <- @mockup.screens}
                id={"#{@id}-screen-#{screen.id}"}
                data-screen={screen.id}
                aria-current={screen.id == @current && "true"}
              >
                <span class="min-w-0">
                  <a href={"#{@screen_path.(screen.id)}#{@query}"} target={@frame} class="break-words">
                    {screen.title}
                  </a>
                  <span :if={screen.id == @mockup.start} class="text-[12.5px] text-muted">
                    {gettext("Start screen")}
                  </span>
                </span>
                <span :if={MapSet.member?(@seen, screen.id)} id={"#{@id}-seen-#{screen.id}"}>
                  <.icon name="hero-check-micro" class="size-3.5 text-success" />
                  <span class="sr-only">{gettext("Seen")}</span>
                </span>
              </li>
            </ol>
          </nav>
        </div>
        <div class="q-mockup-frame">
          <iframe
            id={@frame}
            name={@frame}
            sandbox
            src={"#{@screen_path.(@current)}#{@query}"}
            title={gettext("Mockup screen")}
            phx-update="ignore"
          ></iframe>
          <div
            :for={spot <- @spot}
            id={spot.id}
            class="q-mockup-spot"
            phx-hook="MockupSpot"
            data-x={spot[:x]}
            data-y={spot[:y]}
            phx-mounted={JS.ignore_attributes(["style"])}
          >
            <span :if={spot[:x]} class="q-mockup-dot" aria-hidden="true"></span>
            <div class="q-mockup-field">{render_slot(spot)}</div>
          </div>
        </div>
      </figure>
    </div>
    """
  end

  def view(%{type: %Type{base_view: :image}, player: %{pictures: [_first | _more]}} = assigns) do
    %{pictures: pictures, picture: picture} = assigns.player
    total = length(pictures)
    {file, step, number} = Enum.at(pictures, picture - 1)

    assigns =
      assign(assigns,
        file: file,
        step: step,
        number: number,
        shown: picture,
        total: total
      )

    ~H"""
    <div id={@id} class="grid gap-6">
      <figure id="artifact-player" class="q-player grid gap-2">
        <div class="q-player-stage flex justify-center rounded-field bg-base-200 p-4">
          <img
            src={@path.(@file)}
            alt={
              if @step,
                do:
                  gettext("Picture: %{step}", step: plain_text(VerifyTab.step_title(@number, @step))),
                else: gettext("Image: %{filename}", filename: @file.filename)
            }
            class="h-[70vh] max-w-full rounded-field border border-base-300 object-contain"
          />
        </div>
        <div class="q-player-bar flex flex-wrap items-center gap-2">
          <div class="flex items-center gap-1.5">
            <.button
              id="artifact-picture-prev"
              type="button"
              size="xs"
              phx-click="picture-prev"
              disabled={@shown <= 1}
              class={size_class()}
            >
              <.icon name="hero-chevron-left-micro" class="size-4 shrink-0" />
              <span>{gettext("Previous picture")}</span>
            </.button>
            <span id="artifact-picture-count" class="text-[12.5px] text-muted tabular-nums">
              {gettext("Picture %{number} of %{total}", number: @shown, total: @total)}
            </span>
            <.button
              id="artifact-picture-next"
              type="button"
              size="xs"
              phx-click="picture-next"
              disabled={@shown >= @total}
              class={size_class()}
            >
              <span>{gettext("Next picture")}</span>
              <.icon name="hero-chevron-right-micro" class="size-4 shrink-0" />
            </.button>
          </div>
          <.sizes id={"#{@id}-sizes"} />
        </div>
        <figcaption class="grid gap-0.5 text-[13px]/5">
          <span :if={@step}><.rich text={VerifyTab.step_title(@number, @step)} /></span>
          <span :if={@step && @step.expected} class="text-[12.5px]/5 text-muted">
            <.rich text={rich_gettext("Expected: %{result}", result: Markdown.inline(@step.expected))} />
          </span>
          <span class="text-[12.5px] text-muted break-all">{@file.filename}</span>
        </figcaption>
      </figure>
    </div>
    """
  end

  def view(%{type: %Type{base_view: :image}} = assigns) do
    ~H"""
    <div id={@id} phx-hook="RevealPicture" class="grid gap-6">
      <figure
        :for={{file, place} <- Enum.with_index(@version.files, 1)}
        id={picture_id(place)}
        class="grid gap-2"
      >
        <img
          :if={file.content_type in inline_images()}
          src={@path.(file)}
          alt={gettext("Image: %{filename}", filename: file.filename)}
          class="max-h-[70vh] max-w-full rounded-field border border-base-300 object-contain object-left"
          loading="lazy"
        />
        <p :if={file.content_type not in inline_images()} class="text-[13px]/5 text-muted">
          {gettext("An SVG image is offered as a download only, so no script in it runs here.")}
        </p>
        <figcaption class="flex flex-wrap items-baseline gap-x-2 text-[12.5px]">
          <a href={@path.(file)} download={file.filename} class="text-accent break-all">
            {file.filename}
          </a>
          <span class="text-muted tabular-nums">{file_size(file.size)}</span>
        </figcaption>
      </figure>
    </div>
    """
  end

  def view(%{type: %Type{base_view: :video}} = assigns) do
    assigns =
      assign(assigns,
        videos: Enum.filter(assigns.version.files, &(&1.content_type in @videos)),
        subtitles: Enum.filter(assigns.version.files, &(&1.content_type == @subtitles))
      )

    ~H"""
    <div id={@id} class="grid gap-6">
      <figure
        :for={{file, n} <- Enum.with_index(@videos)}
        id={controls?(@player, n) && "artifact-player"}
        class={["grid gap-2", controls?(@player, n) && "q-player"]}
      >
        <video
          controls
          preload="metadata"
          class="max-h-[70vh] max-w-full rounded-field bg-black"
          aria-label={file.filename}
        >
          <source src={@path.(file)} type={file.content_type} />
          <track
            :for={{track, index} <- Enum.with_index(@subtitles)}
            kind="captions"
            label={track.filename}
            src={@path.(track)}
            default={index == 0}
          />
        </video>
        <div :if={controls?(@player, n)} class="q-player-bar flex flex-wrap items-center gap-2">
          <.speed id={"#{@id}-speed-#{n}"} />
          <.sizes id={"#{@id}-sizes-#{n}"} />
        </div>
        <.speed :if={!controls?(@player, n)} id={"#{@id}-speed-#{n}"} />
        <figcaption class="text-[12.5px] text-muted break-all">{file.filename}</figcaption>
      </figure>
    </div>
    """
  end

  def view(%{type: %Type{base_view: :file}} = assigns) do
    ~H"""
    <div id={@id}>
      <.files id={"#{@id}-files"} files={@version.files} path={@path} />
    </div>
    """
  end

  def view(%{type: %Type{base_view: :structured}} = assigns) do
    ~H"""
    <div id={@id} class="grid gap-4">
      <.structured
        :for={file <- @version.files}
        content={content(@content, file)}
        view={@type.view}
        schema={@type.json_schema}
      />
    </div>
    """
  end

  attr :id, :string, required: true, doc: "the id of the mockup's view (`view/1`)"
  attr :version_id, :string, required: true, doc: "the version's public id"
  attr :areas, :boolean, required: true, doc: "whether the clickable areas are shown"

  attr :commenting, :boolean,
    default: nil,
    doc: "whether the person comments on the mockup; nil for no switch Comment"

  @doc """
  The controls of a mockup of pages, for the header the mockup sits under: the switch
  Comment, which sends `mockup-comment` with the version's id, on a page that takes comments;
  the switch Show clickable areas, which sends `mockup-areas` with the version's id and is off
  while Comment is on; and Full screen, which names the view's `<figure>`
  (`data-full-screen`) for the `MockupFullScreen` hook.
  """
  def mockup_controls(assigns) do
    ~H"""
    <div id={"#{@id}-controls"} class="q-mockup-controls">
      <.comment_switch
        :if={@commenting != nil}
        id={"#{@id}-comment"}
        version_id={@version_id}
        commenting={@commenting}
      />
      <.areas_switch
        id={"#{@id}-areas"}
        version_id={@version_id}
        areas={@areas and !@commenting}
      />
      <.button
        id={"#{@id}-full-screen"}
        type="button"
        size="xs"
        data-full-screen={"#{@id}-figure"}
        title={gettext("Full screen")}
        class={size_class()}
      >
        <.icon name="hero-arrows-pointing-out-micro" class="size-4 shrink-0" />
        <span>{gettext("Full screen")}</span>
      </.button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :version_id, :string, required: true
  attr :areas, :boolean, required: true

  defp areas_switch(assigns) do
    ~H"""
    <.switch
      id={@id}
      label={gettext("Show clickable areas")}
      checked={@areas}
      phx-click="mockup-areas"
      phx-value-id={@version_id}
    />
    """
  end

  attr :id, :string, required: true
  attr :version_id, :string, required: true
  attr :commenting, :boolean, required: true

  defp comment_switch(assigns) do
    ~H"""
    <.switch
      id={@id}
      label={gettext("Comment")}
      checked={@commenting}
      phx-click="mockup-comment"
      phx-value-id={@version_id}
    />
    """
  end

  # The frame's page differs with the clickable areas, and so does its id, so that it loads
  # again; not where the page takes comments, whose frame has every mode.
  defp frame_kind(%{commenting: commenting}) when commenting != nil, do: "-comments"
  defp frame_kind(%{areas: true}), do: ""
  defp frame_kind(_plain), do: "-plain"

  defp mode(%{commenting: true}), do: :comment
  defp mode(%{areas: true}), do: :areas
  defp mode(_plain), do: :plain

  # Only the first film of a version has Cinema and Full screen, so the page has one of each.
  defp controls?(player, n), do: player != nil and n == 0

  attr :id, :string, required: true

  # The VideoSpeed hook sets the film's rate and presses its button; a patch keeps both.
  defp speed(assigns) do
    ~H"""
    <div id={@id} phx-hook="VideoSpeed" phx-update="ignore" class="flex flex-wrap items-center gap-2">
      <span id={"#{@id}-label"} class="text-[12.5px] text-muted">
        {gettext("Speed")}
      </span>
      <div role="group" aria-labelledby={"#{@id}-label"} class="flex items-center gap-1.5">
        <button
          :for={{rate, label} <- speeds()}
          type="button"
          data-rate={rate}
          aria-pressed={to_string(rate == "1")}
          class="btn btn-xs h-7 min-h-7 gap-1.5 border-base-300 bg-base-100 text-[13px]/none font-normal shadow-none aria-pressed:bg-base-300 px-2 tabular-nums"
        >
          {label}
        </button>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true

  # Cinema and Full screen, at the right end of the line under the player. The ArtifactPlayer
  # hook presses Cinema from the browser's storage, changes Full screen to Leave full screen
  # while the `<figure>` is the browser's full screen, and keeps what it set against a patch
  # (`phx-update="ignore"`). Cinema is hidden under 1024 px, where the page has one column.
  defp sizes(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="ArtifactPlayer"
      phx-update="ignore"
      class="ml-auto flex items-center gap-1.5"
    >
      <.button
        id="artifact-cinema"
        type="button"
        size="xs"
        data-cinema-toggle
        aria-pressed="false"
        title={gettext("Cinema: the player takes the width of the page")}
        class={[size_class(), "hidden lg:flex"]}
      >
        <.icon name="hero-arrows-right-left" class="size-4 shrink-0" />
        <span>{gettext("Cinema")}</span>
      </.button>
      <.full_screen id="artifact-full-screen" />
    </div>
    """
  end

  attr :id, :string, required: true

  # The Full screen button of a player, inside the element of its `ArtifactPlayer` hook: the
  # hook shows the `<figure>` around it in the browser's full screen, and the button reads
  # Leave full screen while it does.
  defp full_screen(assigns) do
    ~H"""
    <.button
      id={@id}
      type="button"
      size="xs"
      data-full-screen
      aria-pressed="false"
      title={gettext("Full screen")}
      data-title={gettext("Full screen")}
      data-label={gettext("Full screen")}
      data-leave-title={gettext("Leave full screen (Esc)")}
      data-leave-label={gettext("Leave full screen")}
      class={size_class()}
    >
      <.icon name="hero-arrows-pointing-out-micro" class="size-4 shrink-0" />
      <span data-text>{gettext("Full screen")}</span>
    </.button>
    """
  end

  # The classes that make a `<.button size="xs">` the small button of the Speed row and the
  # player's line: the same height, face and pressed state.
  defp size_class,
    do:
      "h-7 min-h-7 gap-1.5 border-base-300 bg-base-100 text-[13px]/none font-normal shadow-none aria-pressed:bg-base-300 px-2"

  defp inline_images, do: @inline_images

  # The rates of a film's Speed row, each as the `data-rate` the VideoSpeed hook reads and
  # its button's label; the film starts at 1x.
  defp speeds do
    [
      {"0.5", gettext("0.5x")},
      {"1", gettext("1x")},
      {"1.5", gettext("1.5x")},
      {"2", gettext("2x")}
    ]
  end

  defp content(:pending, _file), do: :pending
  defp content(content, file), do: Map.get(content, file.filename)

  attr :id, :string, required: true
  attr :text, :any, required: true
  attr :file, ArtifactFile, required: true
  attr :path, :any, required: true
  attr :proposal, :boolean, required: true

  # A proposal's Sources are a closed fold under its text, as on Explore's tab. Another
  # type's document shows a `## Sources` heading as any other heading.
  defp document(%{text: {:markdown, rendered}} = assigns) do
    {rendered, sources, count} =
      if assigns.proposal,
        do: WorkItemComponents.split_sources(rendered),
        else: {rendered, nil, 0}

    assigns = assign(assigns, rendered: rendered, sources: sources, count: count)

    ~H"""
    <%= case @rendered do %>
      <% {:html, html} -> %>
        <div class="q-ticket-formatted q-written">{html}</div>
        <WorkItemComponents.sources_fold
          :if={@sources}
          id={"#{@id}-sources"}
          sources={@sources}
          count={@count}
        />
      <% {:as_written, written} -> %>
        <div class="grid gap-2">
          <p class="text-[13px]/5 text-muted">{gettext("Shown as written.")}</p>
          <div class="q-ticket-written" phx-no-format>{written}</div>
        </div>
    <% end %>
    """
  end

  defp document(assigns) do
    ~H"""
    <p class="text-[13px]/5 text-muted">
      {gettext("This document is too large to show here. Download it to read it.")}
      <a href={@path.(@file)} download={@file.filename} class="text-accent">
        {gettext("Download %{filename}", filename: @file.filename)}
      </a>
    </p>
    """
  end

  attr :content, :any, required: true
  attr :view, :atom, default: nil
  attr :schema, :map, default: nil, doc: "the type's JSON Schema, for the titles of the rows"

  defp structured(%{content: :pending} = assigns), do: ~H|<div class="min-h-6"></div>|

  defp structured(%{content: {:json, value}} = assigns) do
    {rows, _shown} = rows(value, assigns.view, {assigns.schema, assigns.schema}, 0, @max_values)
    assigns = assign(assigns, rows: rows, cut: values(value, @max_values + 1) > @max_values)

    ~H"""
    <div class="grid gap-2">
      <.value_table rows={@rows} />
      <p :if={@cut} class="text-[13px]/5 text-muted">
        {gettext("Shown: the first %{number} values. Download the file for the rest.",
          number: Format.number(max_values())
        )}
      </p>
    </div>
    """
  end

  defp structured(assigns) do
    ~H"""
    <p class="text-[13px]/5 text-muted">
      {gettext("This file cannot be shown here. Download it to read it.")}
    </p>
    """
  end

  defp max_values, do: @max_values

  attr :rows, :list, required: true

  defp value_table(assigns) do
    ~H"""
    <table class="q-artifact-table w-full border-collapse text-[13px]/5">
      <tbody>
        <tr :for={row <- @rows} class="border-b border-base-300 align-top last:border-b-0">
          <th scope="row" class="w-[1%] py-1.5 pr-4 text-left font-medium">
            <span class="block w-max max-w-[28ch] break-words">{row.key}</span>
          </th>
          <td class="py-1.5 break-words">
            <%= case row.value do %>
              <% {:rows, []} -> %>
                <span class="text-muted">{gettext("(empty)")}</span>
              <% {:rows, nested} -> %>
                <.value_table rows={nested} />
              <% {:markdown, text} -> %>
                <WorkItemComponents.run_text value={%{text: text}} key={:text} written />
              <% {:short_markdown, text} -> %>
                <WorkItemComponents.run_text value={%{text: text}} key={:text} />
              <% {:null} -> %>
                <span class="text-muted">{gettext("(none)")}</span>
              <% {:text, text} -> %>
                <span class="whitespace-pre-wrap">{text}</span>
            <% end %>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  # The rows of a JSON value, and how many values they show, at most `left` more: an
  # object's members by key, a list's items by position from 1, nested values as nested
  # rows. A scalar at the top is one row with no key. `at` is the value's schema and the
  # whole JSON Schema it is a part of, for the members' titles (`member_title/2`).
  defp rows(value, view, at, used, left) when is_map(value) do
    value
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({[], used}, fn {key, member}, {acc, used} ->
      if used >= left do
        {:halt, {acc, used}}
      else
        at = part(at, ["properties", key])
        {cell, used} = cell(member, shown_as(view, key), view, at, used + 1, left)
        {:cont, {[%{key: member_title(at, key), value: cell} | acc], used}}
      end
    end)
    |> then(fn {acc, used} -> {Enum.reverse(acc), used} end)
  end

  defp rows(value, view, at, used, left) when is_list(value) do
    at = part(at, ["items"])

    value
    |> Enum.with_index(1)
    |> Enum.reduce_while({[], used}, fn {item, index}, {acc, used} ->
      if used >= left do
        {:halt, {acc, used}}
      else
        {cell, used} = cell(item, :text, view, at, used + 1, left)
        {:cont, {[%{key: Integer.to_string(index), value: cell} | acc], used}}
      end
    end)
    |> then(fn {acc, used} -> {Enum.reverse(acc), used} end)
  end

  defp rows(value, _view, at, used, _left) do
    {cell, used} = cell(value, :text, nil, at, used + 1, used + 1)
    {[%{key: "", value: cell}], used}
  end

  # The title of the row of the member `key`: the `title` its property has in the type's
  # schema, a text of the harness or of a member, shown as one (`Apiary.ExternalText`);
  # with none, the member's name with a space for each "_" and "-" and a capital first
  # letter, "Acted by" for `acted_by`. No standard type's schema has such a title.
  defp member_title({%{"title" => title}, _root}, key) when is_binary(title),
    do: Apiary.ExternalText.present(title) || member_title(nil, key)

  defp member_title(_at, key) do
    {first, rest} =
      key |> Apiary.ExternalText.lines() |> String.replace(["_", "-"], " ") |> String.split_at(1)

    String.upcase(first) <> rest
  end

  # The part of a value's schema at `path`, a property of an object or the items of a list,
  # through the `$ref`s to the `$defs` of the whole schema, each followed once.
  defp part({schema, root}, path), do: {part(schema, root, path, []), root}

  defp part(%{} = schema, root, path, seen) do
    case {get_in(schema, path), schema} do
      {%{} = found, _schema} ->
        found

      {nil, %{"$ref" => "#/$defs/" <> name}} ->
        if name not in seen,
          do: part(get_in(root, ["$defs", name]), root, path, [name | seen])

      _none ->
        nil
    end
  end

  defp part(_schema, _root, _path, _seen), do: nil

  defp shown_as(:questions, "context"), do: :markdown

  defp shown_as(:questions, key) when key in ~w(question explanation proposal reason),
    do: :short_markdown

  defp shown_as(_view, _key), do: :text

  # How many values `rows/5` would show of a JSON value with no bound, counted up to
  # `limit`: each member or item, nested ones too, and a scalar at the top as one.
  defp values(value, limit) when is_map(value) or is_list(value), do: count(value, 0, limit)
  defp values(_scalar, _limit), do: 1

  defp count(value, counted, limit) when is_map(value),
    do: count(Map.values(value), counted, limit)

  defp count(value, counted, limit) when is_list(value) do
    Enum.reduce_while(value, counted, fn item, counted ->
      if counted >= limit, do: {:halt, counted}, else: {:cont, count(item, counted + 1, limit)}
    end)
  end

  defp count(_scalar, counted, _limit), do: counted

  defp cell(value, _shown_as, view, at, used, left) when is_map(value) or is_list(value) do
    {nested, used} = rows(value, view, at, used, left)
    {{:rows, nested}, used}
  end

  defp cell(nil, _shown_as, _view, _at, used, _left), do: {{:null}, used}

  defp cell(value, shown_as, _view, _at, used, _left)
       when is_binary(value) and shown_as in [:markdown, :short_markdown],
       do: {{shown_as, value}, used}

  defp cell(value, _shown_as, _view, _at, used, _left) when is_binary(value),
    do: {{:text, Apiary.ExternalText.lines(value)}, used}

  defp cell(value, _shown_as, _view, _at, used, _left) when is_boolean(value),
    do: {{:text, if(value, do: "true", else: "false")}, used}

  defp cell(value, _shown_as, _view, _at, used, _left), do: {{:text, to_string(value)}, used}
end

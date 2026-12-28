defmodule ApiaryWeb.WorkItemLive.Feedback do
  # Feedback is the comments a person writes on a stage's outputs before they send them
  # (`Apiary.WorkItems.Feedback`): the form at the place a comment is on, the buttons and the
  # numbers at those places, and the column in the rail that lists the comments and sends
  # them. `ApiaryWeb.WorkItemLive.Show` sends.
  #
  # The page has:
  #
  #   * `drafts`, the person's comments not yet sent, of every stage;
  #   * `writing`, the comment being written: `%{n:, frame:, by:, back:, x:, y:, version:,
  #     spot:, words:, lock:, text:, change:, error:, stage:, tab:}`, `stage` the stage it is
  #     for and `tab` the one it was opened on. `frame` is the DOM id of the output it is
  #     over, nil over a mockup; `by`, the button that opened it, else `x` and `y`, the
  #     click; `lock`, the criterion as shown where its comment has the tick, else nil;
  #   * `changing`, the comments changed in the column, by id: `%{id:, text:, change:, lock:,
  #     error:}`;
  #   * `stage_key`, a number that a sent or added comment raises, so that the field "Comment
  #     on <stage>" is a new one, empty;
  #   * `places`, what a comment in that field can be on beside the whole stage, the entries of
  #     its menu (`placed/1`), and `about`, the one picked, nil for the whole stage: each
  #     `%{version:, spot:, on:, words:}`. An `about` with a text stays on its version when the
  #     output gets a newer one;
  #   * `titles`, by a mockup version's public id, its screens' titles by id; by the name
  #     of an output named after its target (`Apiary.Artifacts.Delivery.name/1`), the target's;
  #     and by the `on` of a film or a picture of a verification, `{words, at}`, `at` the end of
  #     the DOM id of its place in the verification's frame;
  #   * `pinned`, by a mockup version's public id, the pins its frame has;
  #   * `going`, the comment to go to once the page has its tab;
  #   * `offer`, whether the person can comment now (`offer/2`);
  #   * `spot_artifacts`, the artifacts whose versions a comment is on, also where the page
  #     lists none.
  #
  #
  # `ApiaryWeb.WorkItemLive.Show` makes of these what the page shows: `marks`, the comments of
  # the tab's stage at their places (`frame/2`), with `criteria`, those at the criteria's rows
  # of an earlier stage's tab at a later gate (`criteria_marks/2`), nil for none; `column`, `column/1`'s; and `kept`, the
  # comments of the tab's stage that the column does not have, as after Approve. `listed/2`
  # makes a stage's drafts the comments it shows, numbered in the order they were written.
  #
  # A page that connects again, as after a deploy, begins with no form open. The browser
  # sends it the forms that were (`feedback_recover`), each through the empty form of its id
  # (`closed_form/1`), and they open again.
  @moduledoc false

  use ApiaryWeb, :html

  import Phoenix.LiveView, only: [push_event: 3]

  alias Apiary.{Artifacts, Runs}
  alias Apiary.Artifacts.{ChangeOutcome, Delivery, Verification}
  alias Apiary.WorkItems.{Feedback, Spot, WorkItemTarget}
  alias ApiaryWeb.ArtifactComponents
  alias ApiaryWeb.ArtifactLive.{Load, Markdown, MockupViewer}
  alias ApiaryWeb.{Format, TargetComponents}
  alias ApiaryWeb.WorkItemComponents
  alias ApiaryWeb.WorkItemLive.{StageTab, VerifyTab}

  @events ~w(feedback_open feedback_draft feedback_cancel feedback_add feedback_stage
             feedback_about feedback_change feedback_save feedback_delete feedback_go
             feedback_recover)

  @videos Artifacts.Format.video_types()

  def events, do: @events

  def mount(socket) do
    assign(socket,
      offer: false,
      marks: %{on: false, comments: [], writing: nil},
      column: nil,
      kept: [],
      spot_artifacts: [],
      drafts: [],
      writing: nil,
      changing: %{},
      stage_key: 0,
      places: [],
      about: nil,
      titles: %{},
      pinned: %{},
      going: nil
    )
  end

  # load/1 is the socket with the person's comments as they are now, the form of a comment
  # that is gone closed.
  def load(socket) do
    drafts = Feedback.list(scope(socket), socket.assigns.row)
    ids = MapSet.new(drafts, & &1.public_id)

    socket
    |> assign(:drafts, drafts)
    |> update(:changing, &Map.filter(&1, fn {id, _form} -> MapSet.member?(ids, id) end))
    |> titled(for(%{version: %{}} = draft <- drafts, do: Spot.on(draft.version, draft.spot)))
  end

  # placed/1 is the socket with `places`: at a stage with a `verification` output, where the
  # person can comment now, the film of each target's verification that waits for the approval,
  # each picture that proves a criterion there, and the newest version of each output the take
  # in delivers, such as the pull request.
  def placed(%{assigns: %{offer: true, flow: %{stage: %{} = stage} = flow}} = socket) do
    if StageTab.verify?(stage) do
      %{spot_artifacts: artifacts, row: row} = socket.assigns

      {shown, socket} =
        shown(socket, ChangeOutcome.to_approve(artifacts, stage.id, row.take_in))

      changes =
        for %{type: type} = artifact <- Artifacts.of_take_in(artifacts, row.take_in),
            type in delivered(flow),
            %{} = version <- [Artifacts.newest_counted(artifact)],
            do: {version.public_id, nil, on(socket, version.public_id, nil)}

      socket = titled(socket, for({_version, _spot, on} <- changes, do: on))
      socket = update(socket, :titles, &Map.merge(&1, titles_of(shown)))

      places(
        socket,
        for {version, spot, on} <- Enum.map(shown, &Tuple.delete_at(&1, 3)) ++ changes do
          words = words(on, artifacts, socket.assigns.titles)
          %{version: version, spot: spot, on: on, words: words}
        end
      )
    else
      places(socket, [])
    end
  end

  def placed(socket), do: places(socket, [])

  # With no text typed, the entry picked is the newest version's.
  defp places(%{assigns: %{about: about, comment: comment}} = socket, places) do
    about =
      if about && !text(comment),
        do: picked(places, about) || Enum.find(places, &(&1.words == about.words)),
        else: about

    assign(socket, places: places, about: about)
  end

  defp picked(places, %{version: version, spot: spot}),
    do: Enum.find(places, &(&1.version == version and &1.spot == spot))

  defp delivered(flow), do: Enum.map(flow.delivered, & &1.type)

  # about/1 is what the text of "Comment on <stage>" is on, as the menu shows it, nil for the
  # whole stage.
  def about(%{about: nil}), do: nil

  def about(%{places: places, about: about, spot_artifacts: artifacts, titles: titles}) do
    with nil <- picked(places, about) do
      old = old(about.on, artifacts, titles)
      %{about | words: Enum.join([about.words | List.wrap(old && old_words(old))], " · ")}
    end
  end

  # The films and the pictures of `versions` of the verification, in the menu's order, each
  # `{version, spot, on, {words, at}}`: a film for each target; then each picture by the
  # criteria it proves, with its number among those of its first criterion where one of them
  # has another picture, or it proves several. With several targets each has its target's name.
  defp shown(socket, versions) do
    %{spot_artifacts: artifacts, stored_reads: reads} = socket.assigns
    {verifications, reads} = VerifyTab.verifications(artifacts, versions, scope(socket), reads)

    shown =
      for %{version: %{run: run, number: number} = version} = verification <- verifications do
        several? =
          Enum.any?(verifications, fn %{version: %{run: other}} ->
            other.take_in == run.take_in and other.target_id != run.target_id
          end)

        written = counting(artifacts, version.run_id)
        verification = Verification.with_proof(verification, written, run.take_in, number)
        parts = if several?, do: "parts-#{VerifyTab.target_key(verification)}", else: "parts"
        target = if several?, do: List.wrap(verification.target && verification.target.name)

        film =
          for %{version: %{public_id: id}} <- List.wrap(Verification.film(verification)),
              do: {id, nil, [gettext("Film")], "#{parts}-verified"}

        pictures =
          for {{id, file}, words, criterion} <- pictures(verification),
              do: {id, %{"file" => file}, words, "#{parts}-matrix-#{criterion}"}

        for places <- [film, pictures] do
          for {id, spot, words, at} <- places do
            {id, spot, on(socket, id, spot), {Enum.join(words ++ List.wrap(target), " · "), at}}
          end
        end
      end

    {films, pictures} = shown |> Enum.map(&List.to_tuple/1) |> Enum.unzip()
    {Enum.concat(films ++ pictures), assign(socket, :stored_reads, reads)}
  end

  # The artifacts, in which the versions that the run `run_id` wrote count, also once it is
  # cancelled: they are what its verification shows.
  defp counting(artifacts, run_id) do
    for artifact <- artifacts do
      versions =
        for version <- artifact.versions,
            do:
              if(version.run_id == run_id, do: Map.put(version, :cancelled, false), else: version)

      %{artifact | versions: versions}
    end
  end

  defp pictures(%{rows: rows}) do
    linked =
      for %{criterion: criterion, proof: proof} <- rows,
          %{kind: :picture, version: version, file: file} <- proof,
          uniq: true,
          do: {{version.public_id, file.filename}, criterion}

    for picture <- linked |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      [first | _rest] = criteria = for {^picture, criterion} <- linked, do: criterion
      alike = for {other, ^first} <- linked, do: other
      number = Enum.find_index(alike, &(&1 == picture)) + 1

      name =
        if Enum.count(linked, fn {_picture, criterion} -> criterion in criteria end) > 1,
          do: gettext("Picture %{number}", number: Format.number(number)),
          else: gettext("Picture")

      {picture, [name, Enum.map_join(criteria, ", ", &VerifyTab.shown_id/1)], first}
    end
  end

  # Of two with one `on`, the first counts.
  defp titles_of(shown),
    do: for({_version, _spot, on, title} <- Enum.reverse(shown), into: %{}, do: {on, title})

  # The socket with the words of the films and the pictures of `ons` that it has none of yet:
  # those of an earlier verification, or of one that a cancelled run wrote, which comes last.
  defp shown_before(socket, ons) do
    %{spot_artifacts: artifacts, titles: titles} = socket.assigns

    if Enum.any?(ons, &(not is_map_key(titles, &1) and media?(&1, artifacts))) do
      versions =
        for %{type: "verification", name: "main", versions: versions} <- artifacts,
            %{withdrawn: false, run: %{}} = version <- versions,
            do: version

      {shown, socket} = shown(socket, Enum.sort_by(versions, &Artifacts.cancelled?/1))
      assign(socket, :titles, Map.merge(titles_of(shown), titles))
    else
      socket
    end
  end

  defp media?(%{"file" => _name}, _artifacts), do: true

  defp media?(%{"artifact" => _type, "version" => _number} = on, artifacts) do
    version = if not spot?(on), do: version(artifacts, on)
    version != nil and Enum.any?(version.files, &(&1.content_type in @videos))
  end

  defp media?(_on, _artifacts), do: false

  # headed?/2 is whether the card of a sent comment on `on` has its words as the head: an entry
  # of the menu beside the stage.
  def headed?(%{titles: titles, flow: flow}, on),
    do: is_map_key(titles, on) or (flow != nil and on["artifact"] in delivered(flow))

  # at/2 is the end of the DOM id of the place of the comment `draft` in the verification's
  # frame, for a film or a picture; else nil.
  def at(titles, draft) do
    with {_words, at} <- titles[Spot.on(draft.version, draft.spot)], do: at
  end

  # titled/2 reads the titles of the screens that `ons` are on, `t:Spot.on/2` or an artifact
  # comment's `on`, once for each version of a mockup, the names of the targets that the
  # outputs are named after, and the words of the films and the pictures.
  def titled(socket, ons) do
    socket = shown_before(socket, ons)

    titles =
      for %{"artifact" => "mockup", "screen" => _screen} = on <- ons,
          version = version(socket.assigns.spot_artifacts, on),
          not is_map_key(socket.assigns.titles, version.public_id),
          uniq: true,
          into: socket.assigns.titles do
        titles =
          case Load.mockup(Load.type(socket.assigns.row, "mockup"), version) do
            {:ok, %{screens: screens}} -> Map.new(screens, &{&1.id, &1.title})
            _none -> %{}
          end

        {version.public_id, titles}
      end

    after_target = for %{"name" => name} <- ons, Delivery.named?(name), do: name

    if Enum.all?(after_target, &is_map_key(titles, &1)),
      do: assign(socket, :titles, titles),
      else: assign(socket, :titles, Map.merge(titles, target_names(socket, after_target)))
  end

  # The names of the work item's targets by their outputs' names, nil for one of `names` that
  # is of none.
  defp target_names(%{assigns: %{row: row}} = socket, names) do
    targets = WorkItemTarget.targets(row)

    shared =
      Runs.shared_paths(scope(socket), for(%{path: path} when path != nil <- targets, do: path))

    targets
    |> Map.new(
      &{Delivery.name(&1.collection_external_ref), TargetComponents.target_label(&1, shared)}
    )
    |> Enum.into(Map.new(names, &{&1, nil}))
  end

  # worded/2 is the output's frame `frame` with its `words`, and the socket with the titles.
  def worded(frame, socket) do
    on = %{"artifact" => frame.type, "name" => frame[:name] || "main"}
    socket = titled(socket, [on])

    {Map.put(frame, :words, words(on, socket.assigns.spot_artifacts, socket.assigns.titles)),
     socket}
  end

  defp version(artifacts, %{"version" => number} = on) do
    with %{versions: versions} <- output(artifacts, on),
         do: Enum.find(versions, &(&1.number == number))
  end

  defp output(artifacts, %{"artifact" => type} = on),
    do: Enum.find(artifacts, &(&1.type == type and &1.name == (on["name"] || "main")))

  # offer/2 is whether the person can comment at the stage, whose latest run is `attempt`:
  # where Send would take a comment now or once the run that goes on ends (`Feedback.plan/5`).
  def offer(%{assigns: %{can: %{send: true}, row: row}} = socket, attempt) do
    possible =
      case Feedback.plan(scope(socket), row, attempt, %{answers: [], text: "?"},
             expect_stage: row.stage_id
           ) do
        {:ok, %{possible: possible}} -> possible
        {:error, reason} -> {:error, reason}
      end

    offer =
      case possible do
        :ok -> true
        {:error, {:run_active, _run}} -> true
        {:error, {:invalid, :criteria}} -> true
        {:error, reason} -> reason in [:running, :stale, :store_unavailable]
      end

    assign(socket, :offer, offer and not asks_nothing?(socket.assigns.flow))
  end

  def offer(socket, _attempt), do: assign(socket, :offer, false)

  # Whether the work item stays at a gate `none`, which asks no person for changes, in a stage
  # with no run to run again.
  defp asks_nothing?(%{state: :at_gate, at_explore: false, gate_kind: "none"} = flow),
    do: not Enum.any?(flow.runs, &(&1.stage_id == flow.stage.id))

  defp asks_nothing?(_flow), do: false

  # listed/2 is the comments of the page's `drafts` on the stage `stage_id`: `%{id:, n:, words:,
  # text:, change:, lock:, version:, spot:, type:, name:, old:, link:}`, `version` the public
  # id, nil for the whole stage, `old` its number where the output has a newer one, and `link`
  # whether the page has its place: a stage with a verification has none of what it delivers.
  def listed(assigns, stage_id) do
    %{drafts: drafts, spot_artifacts: artifacts, titles: titles, flow: flow} = assigns
    stage = flow && Enum.find(flow.stages, &(&1.id == stage_id))
    placeless = if stage && StageTab.verify?(stage), do: delivered(flow), else: []

    drafts
    |> Enum.filter(&(&1.stage_id == stage_id))
    |> Enum.with_index(1)
    |> Enum.map(fn {draft, n} ->
      artifact = draft.version && draft.version.artifact

      %{
        id: draft.public_id,
        n: n,
        words: draft.version && words(Spot.on(draft.version, draft.spot), artifacts, titles),
        text: draft.text,
        change: draft.change_criterion,
        lock: draft.change_criterion && VerifyTab.shown_id(draft.spot["criterion"]),
        version: draft.version && draft.version.public_id,
        spot: draft.spot,
        type: artifact && artifact.type,
        name: artifact && artifact.name,
        old: draft.version && old(Spot.on(draft.version, draft.spot), artifacts, titles),
        link: artifact != nil and artifact.type not in placeless
      }
    end)
  end

  # The number of the version that `on` is on, where its output has a newer one; for a film or
  # a picture one of the same target, as the runs of every target write versions of the same
  # names.
  defp old(%{"version" => number} = on, artifacts, titles) do
    with %{} = output <- output(artifacts, on),
         output = if(is_map_key(titles, on), do: of_target(output, number), else: output),
         %{number: newest} when newest > number <- Artifacts.newest_counted(output),
         do: number,
         else: (_newest -> nil)
  end

  defp of_target(%{versions: versions}, number) do
    target = versions |> Enum.find(&(&1.number == number)) |> target_id()
    %{versions: Enum.filter(versions, &(target_id(&1) == target))}
  end

  defp target_id(%{run: %{target_id: id}}), do: id
  defp target_id(_version), do: nil

  defp old_words(number),
    do: gettext("Version %{version}", version: Format.number(number))

  # words/3 is the place `on` as a person reads it: "Bookings · Export", “the sentence”, "AC-4",
  # "Film", "Picture · AC-4" or "Spec", with its target where it is one of several outputs
  # named after theirs.
  def words(on, artifacts \\ [], titles \\ %{})

  def words(on, _artifacts, titles) when is_map_key(titles, on), do: elem(titles[on], 0)

  # The whole round of a run.
  def words(%{"run" => _number}, _artifacts, _titles), do: nil
  def words(%{"quote" => sentence}, _artifacts, _titles), do: "“#{sentence}”"
  def words(%{"criterion" => id}, _artifacts, _titles), do: VerifyTab.shown_id(id)
  # A picture of no verification.
  def words(%{"file" => _name}, _artifacts, _titles), do: gettext("Picture")

  def words(%{"screen" => screen} = on, artifacts, titles) do
    version = version(artifacts, on)
    title = get_in(titles, [version && version.public_id, screen]) || screen

    case on["element"] do
      %{"words" => words} -> "#{title} · #{words}"
      _none -> title
    end
  end

  def words(%{"artifact" => type} = on, artifacts, titles) do
    name = on["name"] || "main"

    name =
      cond do
        name == "main" -> nil
        not Delivery.named?(name) -> name
        Enum.count(artifacts, &(&1.type == type and Delivery.named?(&1.name))) > 1 -> titles[name]
        true -> nil
      end

    Enum.join([WorkItemComponents.output_heading(type) | List.wrap(name)], " · ")
  end

  ## What a person does

  # A Comment button, or a sentence (`feedback_frame.js`). Text typed at another place comes
  # along, so a click beside the open form loses none.
  def handle_event("feedback_open", %{"version" => version} = params, socket) do
    with {:ok, spot} <- opened(params),
         true <- takes?(socket.assigns.marks, version, spot) do
      write(socket, params, version, spot)
    else
      _other -> socket
    end
  end

  def handle_event("feedback_draft", params, socket) do
    draft = %{text: params["text"] || "", change: params["change"] == "true", error: nil}

    case {params, socket.assigns} do
      {%{"draft" => id}, %{changing: changing}} when is_map_key(changing, id) ->
        assign(socket, :changing, %{changing | id => Map.merge(changing[id], draft)})

      {%{"draft" => _gone}, _assigns} ->
        socket

      {_new, %{writing: %{}}} ->
        update(socket, :writing, &Map.merge(&1, draft))

      _none ->
        socket
    end
  end

  # A form that was open before the page connected again.
  def handle_event("feedback_recover", %{"draft" => id} = params, socket),
    do:
      handle_event(
        "feedback_draft",
        params,
        handle_event("feedback_change", %{"id" => id}, socket)
      )

  def handle_event("feedback_recover", params, socket) do
    with %{"version" => version} = at <- recovered(params),
         {:ok, spot} <- Spot.cast(at["spot"]),
         socket = commenting(socket, version, spot),
         true <- takes?(socket.assigns.marks, version, spot) do
      handle_event("feedback_draft", params, write(socket, at, version, spot))
    else
      _other -> socket
    end
  end

  def handle_event("feedback_cancel", %{"id" => id}, socket),
    do: update(socket, :changing, &Map.delete(&1, id))

  def handle_event("feedback_cancel", _params, socket), do: assign(socket, :writing, nil)

  def handle_event("feedback_add", params, %{assigns: %{writing: %{} = writing}} = socket) do
    writing = %{writing | text: params["text"] || "", change: params["change"] == "true"}

    case added(socket, given(writing)) do
      {:ok, _draft} -> socket |> assign(:writing, nil) |> load()
      {:error, reason} -> assign(socket, :writing, %{writing | error: error(reason)})
    end
  end

  # "Comment on <stage>", kept as the page's `comment` while it is typed.
  def handle_event("feedback_stage", params, socket) do
    text = params["comment"] || ""

    case text(text) && added(socket, Map.put(on_about(socket) || %{}, :text, text)) do
      nil ->
        socket

      {:ok, _draft} ->
        socket
        |> assign(comment: "", about: nil, move_error: nil)
        |> update(:stage_key, &(&1 + 1))
        |> load()

      {:error, reason} ->
        assign(socket, comment: text, move_error: error(reason))
    end
  end

  # The entry picked in the menu, with none the whole stage.
  def handle_event("feedback_about", params, socket) do
    with %{"version" => version} = at <- recovered(params),
         {:ok, spot} <- Spot.cast(at["spot"]),
         %{} = on <- on(socket, version, spot) do
      socket = titled(socket, [on])
      words = words(on, socket.assigns.spot_artifacts, socket.assigns.titles)
      assign(socket, :about, %{version: version, spot: spot, on: on, words: words})
    else
      _stage -> assign(socket, :about, nil)
    end
  end

  def handle_event("feedback_change", %{"id" => id}, socket) do
    case find(socket, id) do
      nil ->
        socket

      draft ->
        socket
        |> edited()
        |> update(
          :changing,
          &Map.put_new(&1, id, %{
            id: id,
            text: draft.text,
            change: draft.change_criterion,
            lock: lock(socket, draft.spot, draft.change_criterion),
            error: nil
          })
        )
        |> update(:writing, &if(&1 && text(&1.text), do: &1))
    end
  end

  def handle_event("feedback_save", %{"draft" => id} = params, socket) do
    given = %{text: params["text"] || "", change_criterion: params["change"] == "true"}

    case Feedback.change(scope(socket), socket.assigns.row, id, given) do
      {:ok, _draft} ->
        socket |> update(:changing, &Map.delete(&1, id)) |> load()

      {:error, :not_found} ->
        load(socket)

      {:error, reason} ->
        new = %{text: given.text, change: given.change_criterion, error: error(reason)}
        update(socket, :changing, &Map.replace_lazy(&1, id, fn form -> Map.merge(form, new) end))
    end
  end

  def handle_event("feedback_delete", %{"id" => id}, socket) do
    _gone = Feedback.delete(scope(socket), socket.assigns.row, id)
    load(socket)
  end

  def handle_event(_event, _params, socket), do: socket

  # spot/3 opens the form on a click in the mockup `version` (`MockupViewer`), where the page
  # still takes comments.
  def spot(%{assigns: %{marks: %{on: true}}} = socket, version, spot) do
    place = %{"screen" => spot.screen}

    place =
      case spot.element do
        %{words: words, selector: selector} ->
          Map.put(place, "element", %{"words" => words, "selector" => selector})

        nil ->
          place
      end

    if is_map_key(socket.assigns.mockup_viewers, version),
      do: write(socket, %{"x" => spot.x, "y" => spot.y}, version, place),
      else: socket
  end

  def spot(socket, _version, _spot), do: socket

  # The form of a comment on `spot` of `version`, at the place `at`: `frame`, `by`, `x` and
  # `y` (the moduledoc). `place` is what opens it there again (`feedback_recover`).
  defp write(socket, at, version, spot) do
    case on(socket, version, spot) do
      nil ->
        socket

      on ->
        socket = titled(socket, [on])
        at = Map.take(at, ["frame", "by", "x", "y"])
        by = text(at["by"])
        frame = text(at["frame"])

        assign(edited(socket), :writing, %{
          n: System.unique_integer([:positive]),
          frame: frame,
          by: by,
          back: by || (frame && "#{frame}-pick"),
          x: place(at["x"]),
          y: place(at["y"]),
          version: version,
          spot: spot,
          place: Jason.encode!(Map.merge(at, %{"version" => version, "spot" => spot})),
          words: words(on, socket.assigns.spot_artifacts, socket.assigns.titles),
          lock: lock(socket, spot),
          text: if(socket.assigns.writing, do: socket.assigns.writing.text, else: ""),
          change: false,
          error: nil,
          stage: socket.assigns.row.stage_id,
          tab: socket.assigns.tab
        })
    end
  end

  # typed/1 is what the open forms hold of comments on the stage the work item is in, as
  # `Feedback.send_all/5` takes it (`t:Feedback.given/0`).
  def typed(%{assigns: %{writing: writing, changing: changing, row: row}} = socket) do
    %{
      about: on_about(socket),
      new: if(writing && writing.stage == row.stage_id, do: given(writing)),
      changes:
        for {id, form} <- changing, find(socket, id).stage_id == row.stage_id do
          form |> given() |> Map.put(:id, id)
        end
    }
  end

  defp on_about(%{assigns: assigns}) do
    about = about(assigns)
    about && Map.take(about, [:version, :spot])
  end

  defp given(form) do
    form |> Map.take([:text, :version, :spot]) |> Map.put(:change_criterion, form.change)
  end

  # ticked/1 is the criterion as shown of the first comment that Send lets a run change, nil
  # for none.
  def ticked(%{assigns: %{column: %{comments: comments}, changing: changing}} = socket) do
    forms =
      for comment <- comments do
        form = changing[comment.id]
        if form && text(form.text), do: form, else: comment
      end

    Enum.find_value(forms ++ List.wrap(socket.assigns.writing), &if(&1.change, do: &1.lock))
  end

  # sent/1 is the page after a Send, with no form of a comment that was sent.
  def sent(%{assigns: %{row: row}} = socket),
    do: update(socket, :writing, &if(&1 && &1.stage != row.stage_id, do: &1))

  # refused/3 shows in its form why the comment `id` stopped a Send, nil for the new one, and
  # above Send where that form is on another tab.
  def refused(socket, nil, reason) do
    socket = update(socket, :writing, &%{&1 | error: error(reason)})

    if socket.assigns.writing.tab == socket.assigns.tab,
      do: socket,
      else: assign(socket, :move_error, error(reason))
  end

  def refused(socket, id, reason),
    do: update(socket, :changing, &%{&1 | id => %{&1[id] | error: error(reason)}})

  # recovered/1 is the place in the params of `feedback_recover`, none for a comment in the
  # column.
  def recovered(params) do
    with place when is_binary(place) <- params["place"],
         {:ok, %{} = at} <- Jason.decode(place) do
      at
    else
      _none -> %{}
    end
  end

  # The mockup `version` takes clicks again, as it did where the comment is on a place in it.
  defp commenting(socket, version, %{"screen" => _screen}) do
    case socket.assigns.mockup_viewers do
      %{^version => %{commenting: false} = viewer} ->
        update(
          socket,
          :mockup_viewers,
          &Map.put(&1, version, MockupViewer.comment(socket, viewer))
        )

      _other ->
        socket
    end
  end

  defp commenting(socket, _version, _spot), do: socket

  # The page with the forms of changed comments that hold another text than the comment.
  defp edited(socket) do
    update(
      socket,
      :changing,
      &Map.filter(&1, fn {id, form} ->
        draft = find(socket, id)
        {form.text, form.change} != {draft.text, draft.change_criterion}
      end)
    )
  end

  defp added(socket, draft),
    do:
      Feedback.add(scope(socket), socket.assigns.row, draft,
        expect_stage: socket.assigns.row.stage_id
      )

  defp takes?(%{on: true}, _version, _spot), do: true
  defp takes?(%{criteria: %{version: version}}, version, %{"criterion" => _id}), do: true
  defp takes?(_marks, _version, _spot), do: false

  defp opened(%{"kind" => "output"}), do: {:ok, nil}

  defp opened(%{"kind" => "criterion", "target" => id}) when is_binary(id),
    do: {:ok, %{"criterion" => id}}

  defp opened(%{"kind" => "sentence", "target" => sentence}) when is_binary(sentence),
    do: {:ok, %{"quote" => sentence}}

  defp opened(_params), do: :error

  # The `on` of a comment on the version with the public id `id`, of those the page has.
  defp on(%{assigns: assigns}, id, spot) do
    Enum.find_value(assigns.spot_artifacts, fn artifact ->
      with %{} = version <- Enum.find(artifact.versions, &(&1.public_id == id)),
           do: Spot.on(%{version | artifact: Map.take(artifact, [:type, :name])}, spot)
    end)
  end

  # The criterion as shown where a comment on it has the tick: the criteria are locked at the
  # stage, whose gate asks, or the comment has the tick already.
  defp lock(socket, spot, ticked \\ false)

  defp lock(%{assigns: assigns}, %{"criterion" => id}, ticked) do
    gate? = match?(%{state: :at_gate, at_explore: false}, assigns.flow)

    if ticked or (gate? and Enum.any?(assigns.note_criteria, &(&1.id == id))),
      do: VerifyTab.shown_id(id)
  end

  defp lock(_socket, _spot, _ticked), do: nil

  # find/2 is the person's comment with the public id `id`, nil for none.
  def find(socket, id), do: Enum.find(socket.assigns.drafts, &(&1.public_id == id))

  defp place(value) when is_integer(value), do: value
  defp place(_none), do: nil

  defp text(value) when is_binary(value), do: if(String.trim(value) != "", do: value)
  defp text(_none), do: nil

  # error/1 is why a comment was not kept.
  def error({:invalid, %{text: :blank}}), do: gettext("Write your comment.")

  def error({:invalid, %{text: reason}}), do: WorkItemComponents.comment_error(reason, :comment)
  def error(:not_approver), do: WorkItemComponents.comment_error(:not_approver, :comment)

  # The stage, its criteria or the output changed after the page showed it.
  def error({:invalid, _place}), do: error(:stage_changed)

  def error(:stage_changed),
    do:
      gettext(
        "Check the page, then try again. The work item changed, so your comment was not saved."
      )

  def error(reason) when reason in [:forbidden, :not_found, :not_live],
    do:
      gettext(
        "Reload the page. Your access or the work item changed, so your comment was not saved."
      )

  def error(_reason), do: gettext("Try again. Qory Apiary could not save your comment.")

  ## The mockup

  # pinned/2 gives each mockup's viewer the pins of `comments`, the tab's. A frame that shows
  # others loads its screen again, with the first place that differs about where it was.
  def pinned(socket, comments) do
    Enum.reduce(socket.assigns.mockup_viewers, socket, fn {id, viewer}, socket ->
      pins =
        comments
        |> Enum.filter(&(&1.version == id and &1.spot))
        |> Enum.group_by(& &1.spot["screen"], &{&1.n, get_in(&1.spot, ["element", "selector"])})

      had = socket.assigns.pinned[id]

      if pins == (had || %{}) do
        socket
      else
        viewer = MockupViewer.pins(socket, viewer, pins)
        socket = update(socket, :mockup_viewers, &Map.put(&1, id, viewer))
        was = (had || %{})[viewer.current] || []
        now = pins[viewer.current] || []

        # A viewer made for this page build has not been drawn.
        if had != nil and was != now,
          do: open(socket, viewer, viewer.current, changed(was, now)),
          else: socket
      end
      |> update(:pinned, &Map.put(&1, id, pins))
    end)
    |> update(:pinned, &Map.take(&1, Map.keys(socket.assigns.mockup_viewers)))
  end

  # The place of the pin that differs: a new one, else one that is gone.
  defp changed(was, now) do
    places = fn pins -> Enum.map(pins, &elem(&1, 1)) end

    case (places.(now) -- places.(was)) ++ (places.(was) -- places.(now)) do
      [selector | _rest] when is_binary(selector) -> {selector, nil}
      _none -> nil
    end
  end

  # open/4 loads `screen` in the frame of `viewer`, with the element `at` in sight.
  def open(socket, viewer, screen, at) do
    path =
      &ArtifactComponents.mockup_path(
        scope(socket),
        socket.assigns.number,
        viewer.version,
        viewer.token,
        &1
      )

    MockupViewer.open(socket, viewer, path, screen, at)
  end

  # show/4 brings the place `target` of the output with the DOM id `frame` into view, or the
  # sentence `quote` (`feedback_frame.js`).
  def show(socket, frame, target \\ nil, quote \\ nil),
    do: push_event(socket, "feedback:show", %{id: frame, target: target, quote: quote})

  defp scope(socket), do: socket.assigns.current_scope

  ## At the places

  # frame/2 is the attributes of the element of an output's version, `version` its public id,
  # that `feedback_frame.js` reads. `feedback` is the page's `marks`, `%{on:, comments:,
  # writing:}`, `on` whether the person can comment on the tab's outputs now; nil where the
  # output takes no comments, as in a fold of an earlier run.
  def frame(nil, _version), do: []

  def frame(feedback, version) do
    marks =
      for %{version: ^version, spot: %{"quote" => at}, n: n} <- feedback.comments,
          do: %{n: n, at: at}

    writing =
      case feedback.writing do
        %{version: ^version, spot: %{"quote" => at}} -> at
        _other -> nil
      end

    [
      "phx-hook": "FeedbackFrame",
      "data-version": if(feedback.on, do: version),
      "data-label": gettext("Comment on %{stage}", stage: "{}"),
      "data-sentences": Jason.encode!(%{marks: marks, writing: writing})
    ]
  end

  attr :id, :string, required: true, doc: "the DOM id of the output's element"
  attr :feedback, :map, required: true
  attr :version, :string, default: nil
  attr :words, :string, required: true
  attr :button, :boolean, default: true, doc: "whether the header has Comment"

  # over/1 is what an output's element (`frame/2`) has over the output: Comment in its header,
  # the numbers of its sentences and the form of a comment being written.
  def over(assigns) do
    ~H"""
    <.comment_button
      :if={@button}
      id={"#{@id}-comment"}
      kind="output"
      feedback={@feedback}
      version={@version}
      frame={@id}
      words={@words}
      class="q-fb-head"
    />
    <div id={"#{@id}-marks"} class="q-fb-marks" phx-update="ignore"></div>
    <.field :if={@feedback.writing && @feedback.writing.frame == @id} writing={@feedback.writing} />
    """
  end

  attr :id, :string, required: true
  attr :kind, :string, required: true, values: ~w(output criterion)
  attr :feedback, :map, required: true
  attr :version, :string, default: nil, doc: "the public id of the version it is on"
  attr :frame, :string, required: true, doc: "the DOM id of the output's frame"
  attr :target, :string, default: nil, doc: "the criterion's id"
  attr :words, :string, required: true, doc: "the place, for its name"
  attr :class, :any, default: nil

  # comment_button/1 is the button Comment on an output or on a criterion, with the numbers of
  # the comments there; the numbers alone where the person cannot comment now.
  def comment_button(assigns) do
    assigns =
      assign(
        assigns,
        :numbers,
        for(
          %{version: version, spot: spot, n: n} <- assigns.feedback.comments,
          version == assigns.version and version != nil,
          spot == if(assigns.kind == "criterion", do: %{"criterion" => assigns.target}),
          do: n
        )
      )

    ~H"""
    <button
      :if={@feedback.on and @version != nil}
      id={@id}
      type="button"
      class={["q-fb-btn", @class]}
      phx-click="feedback_open"
      phx-value-kind={@kind}
      phx-value-version={@version}
      phx-value-frame={@frame}
      phx-value-target={@target}
      phx-value-by={@id}
      aria-label={gettext("Comment on %{stage}", stage: @words)}
      title={gettext("Comment")}
    >
      <span :for={n <- @numbers} class="q-fb-n">{n}</span>
      <.icon :if={@numbers == []} name="hero-chat-bubble-left-ellipsis" class="size-4" />
    </button>
    <span :if={not @feedback.on and @numbers != []} id={@id} class={["q-fb-btn", @class]}>
      <span :for={n <- @numbers} class="q-fb-n">{n}</span>
    </span>
    """
  end

  attr :writing, :map, required: true

  # field/1 is the form of the comment being written, over the output it is on, at the click
  # or at the button that opened it (`mockup_spot.js`).
  def field(assigns) do
    ~H"""
    <div
      id={"work-item-feedback-field-#{@writing.n}"}
      phx-hook="MockupSpot"
      data-x={@writing.x}
      data-y={@writing.y}
      data-by={@writing.by}
      phx-mounted={JS.ignore_attributes(["style"])}
    >
      <div class="q-mockup-field"><.new_comment writing={@writing} /></div>
    </div>
    """
  end

  attr :writing, :map, required: true

  # new_comment/1 is the form of the comment being written.
  def new_comment(assigns) do
    ~H"""
    <.comment_form
      id="work-item-feedback-new"
      draft={@writing}
      submit="feedback_add"
      action={gettext("Add")}
      back={@writing.back}
    >
      <p class="q-fb-spot" title={@writing.words}>{@writing.words}</p>
    </.comment_form>
    """
  end

  attr :id, :string, required: true
  attr :draft, :map, required: true, doc: "the page's `writing` or `changing`"
  attr :submit, :string, required: true
  attr :action, :string, required: true
  attr :filled, :boolean, default: true
  attr :back, :string, default: nil, doc: "the id of the element with the focus after it"
  slot :inner_block

  defp comment_form(assigns) do
    ~H"""
    <form
      id={@id}
      class="q-fb-form"
      phx-change={draft_change("feedback_draft")}
      phx-submit={@submit}
      data-back={@back}
      novalidate
    >
      {render_slot(@inner_block)}
      <input :if={@draft[:id]} type="hidden" name="draft" value={@draft.id} />
      <input :if={@draft[:place]} type="hidden" name="place" value={@draft.place} />
      <textarea
        id={"#{@id}-text"}
        name="text"
        rows="1"
        class="textarea"
        aria-label={gettext("Comment")}
        aria-invalid={@draft.error && "true"}
        aria-describedby={@draft.error && "#{@id}-error"}
        phx-blur={JS.remove_attribute("phx-debounce")}
        phx-no-format
      >{["\n", @draft.text]}</textarea>
      <label :if={@draft.lock} class="q-fb-let">
        <input
          id={"#{@id}-change"}
          type="checkbox"
          name="change"
          value="true"
          checked={@draft.change}
          class="checkbox checkbox-xs checkbox-primary"
        />{let_words(@draft.lock)}
      </label>
      <p :if={@draft.error} id={"#{@id}-error"} class="q-xp-err" role="alert">
        <.icon name="hero-exclamation-triangle-micro" class="size-3.5" /><.rich text={@draft.error} />
      </p>
      <div class="q-fb-acts">
        <.button
          id={"#{@id}-cancel"}
          type="button"
          size="xs"
          phx-click="feedback_cancel"
          phx-value-id={@draft[:id]}
          data-cancel
        >
          {gettext("Cancel")}
        </.button>
        <.button type="submit" size="xs" variant={if @filled, do: "primary", else: "default"}>
          {@action}
        </.button>
      </div>
    </form>
    """
  end

  attr :id, :string, required: true

  # closed_form/1 is in the place of a form of a comment that is not open. A page that
  # connects again renders it, and the browser sends it what the open form of that id had.
  defp closed_form(assigns) do
    ~H"""
    <form
      id={@id}
      phx-change={draft_change("feedback_draft")}
      phx-auto-recover="feedback_recover"
      novalidate
      hidden
    >
    </form>
    """
  end

  defp let_words(criterion), do: gettext("Let the run change %{criterion}", criterion: criterion)

  ## The column

  # The DOM id of the form with "Comment on <stage>", which the fields of the decisions and
  # the tracks belong to also.
  def form_id, do: "work-item-feedback-stage"

  attr :id, :string, default: "work-item-feedback"
  attr :number, :integer, required: true

  attr :column, :map,
    default: nil,
    doc:
      "`%{stage:, seen:, questions:, answered:, decisions:, comments:, on:, text:, key:, places:, about:, writing:, changing:, filled:, send:, approve_off:, unread:, error:}`, `send` nil where Approve takes its place; nil for the buttons alone"

  attr :form, :boolean,
    default: false,
    doc: "whether a track's radios need the form, with no column"

  attr :bar, :boolean,
    default: false,
    doc: "whether it stays at the foot of a window under 1007 px: where the stage waits for it"

  slot :approve, doc: "Approve"
  slot :error, doc: "why an act of the card was not made"
  slot :line, doc: "what the acts wait for, in place of the line above them"

  # column/1 is the foot of the stage's card in the rail: the field for a comment on the whole
  # stage, one line, Approve and Send, and under them all that can grow: the open questions,
  # each a link to its place, the decisions the person changed, and their comments, the newest
  # first. Under 1007 px a `bar` stays at the foot of the window, and what can grow is folded.
  def column(assigns) do
    ~H"""
    <div id={@id} class={["q-fb", @bar && "q-fb-bar"]} phx-hook={@bar && "FootBar"}>
      <form
        :if={@column || @form}
        id={form_id()}
        class="q-fb-stage"
        phx-change={draft_change("answer_draft")}
        phx-submit="feedback_stage"
        phx-auto-recover="answer_recover"
        novalidate
        hidden={!(@column && @column.on)}
      >
        <input type="hidden" name="number" value={@number} />
        <div :if={@column && @column.on} class={["q-fb-about", menu?(@column) && "textarea"]}>
          <.about_menu
            :if={menu?(@column)}
            id={"#{@id}-about"}
            field={"#{@id}-stage-text-#{@column.key}"}
            stage={@column.stage}
            places={@column.places}
            about={@column.about}
          />
          <textarea
            id={"#{@id}-stage-text-#{@column.key}"}
            name="comment"
            rows="1"
            class={!menu?(@column) && "textarea"}
            placeholder={gettext("Comment on %{stage}", stage: about_words(@column))}
            aria-label={gettext("Comment on %{stage}", stage: about_words(@column))}
            phx-blur={JS.remove_attribute("phx-debounce")}
            phx-no-format
          >{["\n", @column.text]}</textarea>
        </div>
        <.button
          :if={@column && @column.on}
          id={"#{@id}-stage-add"}
          type="submit"
          size="xs"
          variant={if @column.filled == :stage, do: "primary", else: "default"}
        >
          {gettext("Add")}
        </.button>
      </form>
      <div
        :if={@approve != [] or (@column && (@column.send || @column.error))}
        id={"#{@id}-foot"}
        class="q-fb-foot"
      >
        <p :if={@column && @column.error} id={"#{@id}-error"} class="q-xp-err" role="alert">
          <.icon name="hero-exclamation-triangle-micro" class="size-3.5" /><.rich text={@column.error} />
        </p>
        {render_slot(@error)}
        <div class="q-fb-line">
          <button
            :if={@bar and more_words(@column)}
            id={"#{@id}-fold"}
            type="button"
            class="q-fb-fold"
            aria-expanded="false"
            aria-controls={"#{@id}-more"}
            phx-click={JS.toggle_attribute({"aria-expanded", "true", "false"})}
            phx-mounted={JS.ignore_attributes(["aria-expanded"])}
          >
            <.icon name="hero-chevron-right-micro" class="q-xp-chev size-3.5" />{more_words(@column)}
          </button>
          {render_slot(@line)}
          <p :if={@line == [] and unread?(@column, @approve)} id={"#{@id}-unread"}>
            {ngettext(
              "Approve leaves 1 comment unread.",
              "Approve leaves %{number} comments unread.",
              @column.unread,
              number: Format.number(@column.unread)
            )}
          </p>
          <p
            :if={
              (@line == [] and !unread?(@column, @approve) and @column) && @column.questions != [] &&
                @column.answered
            }
            id={"#{@id}-answered"}
          >
            {gettext("%{answered} of %{total} answered",
              answered: Format.number(@column.answered),
              total: Format.number(length(@column.questions))
            )}
          </p>
        </div>
        <div class="q-wi-acts">
          {render_slot(@approve)}
          <.button
            :if={@column && @column.send}
            id={"#{@id}-send"}
            type="button"
            phx-click="send"
            phx-value-number={@number}
            phx-value-seen={@column.seen}
            variant={if @column.filled == :send, do: "primary", else: "default"}
            disabled={@column.send.disabled}
          >
            <.icon name="hero-play-micro" class="size-3.5" />{@column.send.words}
          </.button>
        </div>
      </div>
      <div :if={@column} id={"#{@id}-more"} class="q-fb-more">
        <section
          :if={@column.questions != []}
          id={"#{@id}-questions"}
          class="q-fb-part"
          aria-labelledby={"#{@id}-questions-h"}
        >
          <h3 id={"#{@id}-questions-h"} class="q-fb-h">{gettext("Questions")}</h3>
          <.places id={"#{@id}-question"} questions={@column.questions} />
        </section>
        <section
          :if={@column.decisions != []}
          id={"#{@id}-decisions"}
          class="q-fb-part"
          aria-labelledby={"#{@id}-decisions-h"}
        >
          <h3 id={"#{@id}-decisions-h"} class="q-fb-h">{gettext("Decisions")}</h3>
          <.places id={"#{@id}-decision"} questions={@column.decisions} />
        </section>
        <.comments
          :if={@column.on or @column.comments != []}
          id={@id}
          comments={Enum.reverse(@column.comments)}
          stage={@column.stage}
          change={@column.on}
          changing={@column.changing}
          filled={!@column.writing and map_size(@column.changing) == 1}
        />
      </div>
      <%!-- Last, so of two forms that open again this one has the focus. --%>
      <.closed_form :if={@column && @column.on && !@column.writing} id="work-item-feedback-new" />
    </div>
    """
  end

  defp unread?(column, approve), do: approve != [] and column != nil and column.unread > 0

  # The button that opens what a bar folds: how many comments, else the heading of what is
  # there; nil for nothing.
  defp more_words(%{comments: [_ | _] = comments}) do
    ngettext("%{number} comment", "%{number} comments", length(comments),
      number: Format.number(length(comments))
    )
  end

  defp more_words(%{questions: [_ | _]}), do: gettext("Questions")
  defp more_words(%{decisions: [_ | _]}), do: gettext("Decisions")
  defp more_words(_column), do: nil

  # menu?/1 is whether the field "Comment on <stage>" of the column has its menu.
  def menu?(%{places: places, about: about}), do: places != [] or about != nil

  defp about_words(%{about: about, stage: stage}), do: if(about, do: about.words, else: stage)

  attr :id, :string, required: true
  attr :field, :string, required: true, doc: "the DOM id of the field under it"
  attr :stage, :string, required: true
  attr :places, :list, required: true
  attr :about, :map, required: true

  # about_menu/1 is the menu over the field "Comment on <stage>": what the comment is on.
  defp about_menu(assigns) do
    ~H"""
    <input :if={@about} type="hidden" name="place" value={place_json(@about)} />
    <div
      id={@id}
      class="q-fb-menu dropdown dropdown-end"
      phx-hook="Menu"
      data-float
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id={"#{@id}-button"}
        type="button"
        class="q-fb-menu-btn"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={gettext("About: %{place}", place: about_words(assigns))}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <span class="truncate">{about_words(assigns)}</span>
        <.icon name="hero-chevron-down-micro" class="size-4 text-faint" />
      </button>
      <ul
        class="q-rowmenu-list menu menu-sm dropdown-content"
        role="menu"
        aria-label={gettext("About")}
        popover="manual"
        phx-mounted={JS.ignore_attributes(["style"])}
      >
        <.menu_item checked={@about == nil} phx-click={about("", @field)}>{@stage}</.menu_item>
        <.menu_item
          :for={place <- @places}
          checked={@about != nil and picked([place], @about) != nil}
          phx-click={about(place_json(place), @field)}
        >
          {place.words}
        </.menu_item>
      </ul>
    </div>
    """
  end

  defp about(place, field),
    do: "feedback_about" |> JS.push(value: %{place: place}) |> JS.focus(to: "##{field}")

  defp place_json(place), do: Jason.encode!(Map.take(place, [:version, :spot]))

  attr :id, :string, required: true

  attr :questions, :list,
    required: true,
    doc: "`%{number:, text:, answered:, path:, here:}`, `here` a place on this tab"

  defp places(assigns) do
    ~H"""
    <ol class="q-fb-qs">
      <li :for={question <- @questions} id={"#{@id}-#{question.number}"}>
        <.link
          href={question.here && question.path}
          patch={if(!question.here, do: question.path)}
        >
          <span class="q-fb-q-n">{question.number}</span>
          <span class="truncate"><.rich text={Markdown.inline(question.text)} /></span>
          <.icon :if={question.answered} name="hero-check-micro" class="size-3.5 text-success" />
          <span :if={question.answered} class="sr-only">{gettext("Answered")}</span>
        </.link>
      </li>
    </ol>
    """
  end

  attr :id, :string, required: true
  attr :comments, :list, required: true
  attr :stage, :string, required: true
  attr :heading, :any, default: nil, doc: "the heading, Comments by default"

  attr :change, :boolean,
    default: false,
    doc: "whether each comment has Change; Delete it always has"

  attr :changing, :map, default: %{}, doc: "the forms open, by the comment's id"
  attr :filled, :boolean, default: true, doc: "whether Save is the filled button"

  # comments/1 is the person's comments not yet sent, each with its number and its place, a
  # link to it.
  def comments(assigns) do
    ~H"""
    <section id={"#{@id}-comments"} class="q-fb-part" aria-labelledby={"#{@id}-comments-h"}>
      <h3
        id={"#{@id}-comments-h"}
        class="q-fb-h"
        tabindex="-1"
        phx-hook="FocusOn"
      >
        {@heading || gettext("Comments")}
        <span :if={@comments != []} id={"#{@id}-count"}>{Format.number(length(@comments))}</span>
      </h3>
      <ol :if={@comments != []} class="q-fb-list">
        <li :for={comment <- @comments} id={"#{@id}-#{comment.id}"}>
          <span class="q-fb-n">{comment.n}</span>
          <div class="min-w-0">
            <button
              :if={comment.link}
              id={"#{@id}-#{comment.id}-go"}
              type="button"
              class="q-fb-spot"
              phx-click="feedback_go"
              phx-value-id={comment.id}
              title={if(comment.lock, do: let_words(comment.lock), else: comment.words)}
              phx-no-format
            >{comment.words}<span :if={comment.old}> · {old_words(comment.old)}</span><.icon :if={comment.lock} name="hero-lock-open-micro" class="q-fb-open size-3.5" /><span :if={comment.lock} class="sr-only">{let_words(comment.lock)}</span></button>
            <span :if={!comment.link} class="q-fb-spot" phx-no-format>{comment.words || @stage}<span :if={comment.old}> · {old_words(comment.old)}</span></span>
            <p :if={!@changing[comment.id]} class="q-fb-text" phx-no-format>{comment.text}</p>
            <.closed_form
              :if={@change and !@changing[comment.id]}
              id={"#{@id}-#{comment.id}-form"}
            />
            <div
              :if={@changing[comment.id]}
              id={"#{@id}-#{comment.id}-changing"}
              phx-hook="MockupSpot"
              phx-mounted={JS.ignore_attributes(["style"])}
            >
              <.comment_form
                id={"#{@id}-#{comment.id}-form"}
                draft={@changing[comment.id]}
                submit="feedback_save"
                action={gettext("Save")}
                filled={@filled}
                back={"#{@id}-#{comment.id}-change"}
              />
            </div>
          </div>
          <span :if={!@changing[comment.id]} class="q-fb-row-acts">
            <button
              :if={@change}
              id={"#{@id}-#{comment.id}-change"}
              type="button"
              class="q-fb-btn"
              phx-click="feedback_change"
              phx-value-id={comment.id}
              aria-label={gettext("Change")}
              aria-describedby={"#{@id}-#{comment.id}"}
              title={gettext("Change")}
            >
              <.icon name="hero-pencil-square-micro" class="size-3.5" />
            </button>
            <button
              id={"#{@id}-#{comment.id}-delete"}
              type="button"
              class="q-fb-btn"
              phx-click={
                JS.push("feedback_delete", value: %{id: comment.id})
                |> JS.focus(to: "##{@id}-comments-h")
              }
              aria-label={gettext("Delete")}
              aria-describedby={"#{@id}-#{comment.id}"}
              title={gettext("Delete")}
            >
              <.icon name="hero-trash-micro" class="size-3.5" />
            </button>
          </span>
        </li>
      </ol>
    </section>
    """
  end

  # send_words/1 is Send with what it sends, by the numbers of `t:Feedback.plan/0`: "Send 2
  # answers and 3 comments"; "Send" for nothing.
  def send_words(%{
        answers: answers,
        decisions: decisions,
        comments: comments,
        reopened: reopened
      }) do
    comments = comments + reopened

    parts =
      Enum.reject(
        [
          answers > 0 &&
            ngettext("1 answer", "%{number} answers", answers, number: Format.number(answers)),
          decisions > 0 &&
            ngettext("1 decision", "%{number} decisions", decisions,
              number: Format.number(decisions)
            ),
          comments > 0 &&
            ngettext("1 comment", "%{number} comments", comments, number: Format.number(comments))
        ],
        &(!&1)
      )

    case parts do
      [] ->
        gettext("Send")

      [one] ->
        gettext("Send %{what}", what: one)

      [one, other] ->
        gettext("Send %{what} and %{more}", what: one, more: other)

      [one, two, three] ->
        gettext("Send %{what}, %{next} and %{more}", what: one, next: two, more: three)
    end
  end

  # spot?/1 is whether `on` has a place in its output.
  def spot?(on), do: Enum.any?(~w(quote criterion screen file), &is_map_key(on, &1))

  # version_id/4 is the public id of the version `number` of an output, nil for none.
  def version_id(artifacts, type, name, number) do
    with %{public_id: id} <-
           version(artifacts, %{"artifact" => type, "name" => name, "version" => number}),
         do: id
  end

  # criteria_marks/2 is `marks` for the rows of the criteria in the version `version`: those
  # that a later stage's gate gives them, else the tab's.
  def criteria_marks(%{criteria: %{version: version} = marks}, version), do: marks
  def criteria_marks(marks, _version), do: marks

  # criteria_version/1 is the public id of the newest acceptance criteria of `artifacts`, those
  # that Verify's list shows; nil for none.
  def criteria_version(artifacts) do
    with %{} = artifact <-
           Enum.find(artifacts, &(&1.type == "acceptance-criteria" and &1.name == "main")),
         %{public_id: id} <- Artifacts.newest_counted(artifact),
         do: id
  end
end

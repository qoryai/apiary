defmodule ApiaryWeb.WorkItemLive.VerifyTab do
  # The parts of the tab of a stage with a `verification` output, as a run's
  # `verification.json` has them: the verification frame, for each target the one film and
  # the list of the acceptance criteria, each with its state and a link to its moment in the
  # film, and after a member accepted an escalation, who accepted it; and the table of the
  # acceptance criteria, on the tab of the stage that wrote them. And the demo scenarios of
  # such a stage, which the page of a scenario's film or pictures shows.
  #
  # Qory Apiary reads these from the JSON documents as the run wrote them, and parses no
  # Markdown of them: it takes each criterion's words from the newest acceptance criteria,
  # by the criterion's id.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.{Artifacts, Runs, Targets}
  alias Apiary.Artifacts.Verification
  alias ApiaryWeb.ArtifactComponents
  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.SourceComponents
  alias ApiaryWeb.TargetComponents
  alias ApiaryWeb.WorkItemComponents
  alias ApiaryWeb.WorkItemLive.{Feedback, GateChanges}

  # The types whose versions are a scenario's film or pictures.
  @media ~w(demo-video screenshot)
  @subtitles "text/vtt; charset=utf-8"
  @images Verification.image_types()

  @doc false
  # media/0 is the types of a scenario's film or pictures.
  @spec media() :: [String.t()]
  def media, do: @media

  ## verification.json and acceptance-criteria.json

  @doc false
  # shown_id/1 is a criterion's id as a page shows it, in upper case: `AC-4` for `ac-4`.
  @spec shown_id(String.t()) :: String.t()
  def shown_id(id), do: String.upcase(id)

  @doc false
  # newest_criteria/2 is the newest acceptance criteria of `artifacts`
  # (`Apiary.Artifacts.list/1`): the newest version of `acceptance-criteria` `main` that no
  # cancelled run wrote, when it is no withdrawal, read as `Verification.criteria/1`, with
  # that version (nil for none) and `reads` with what it read (`stored_json/3`).
  @spec newest_criteria([map], map) :: {map | nil, map | nil, map}
  def newest_criteria(artifacts, reads) do
    with %{} = artifact <-
           Enum.find(artifacts, &(&1.type == "acceptance-criteria" and &1.name == "main")),
         %{withdrawn: false} = version <- Artifacts.newest_counted(artifact) do
      reads = stored_json(reads, version.public_id, version)
      {Verification.criteria(reads[{:json, version.public_id}]), version, reads}
    else
      _none -> {nil, nil, reads}
    end
  end

  ## The scenarios

  @doc false
  # scenarios/5 is the stage `stage_id`'s scenarios of the take in `take_in`, in scenario
  # order, from `artifacts` (`Apiary.Artifacts.list/1`, without a withdrawn name):
  # `%{key:, number:, title:, steps:, kind:, artifact:, version:}`, `kind` `:film` for a
  # `demo-video` version and `:pictures` for a `screenshot` one, `steps` each `%{title:,
  # expected:}`. `key` is the scenario's name, unique among the scenarios.
  #
  # Each `demo-evidence` name's newest version at the stage gives one scenario: its film or
  # pictures (`media`), title and steps; with `commit`, only the evidence of that commit.
  # At a stage with no `demo-evidence`, each `demo-video` and `screenshot` name's newest
  # version is a scenario, but for the pictures of the locked checks (`checks?/1`), with the
  # title and steps of the newest `demo-script` of the same name. Only the versions that a
  # run of the take in wrote count (`Apiary.Artifacts.of_take_in/2`), and a version a
  # cancelled run wrote counts for none (`Apiary.Artifacts.cancelled?/1`). `read_json` is a version's JSON
  # document, nil for none, for each version of `documents/3`.
  @spec scenarios([map], String.t(), integer | nil, String.t() | nil, (map -> map | nil)) ::
          [map]
  def scenarios(artifacts, stage_id, take_in, commit, read_json) do
    artifacts = Artifacts.of_take_in(artifacts, take_in)

    case evidence(artifacts, stage_id) do
      [] -> media_scenarios(artifacts, stage_id, read_json)
      evidence -> evidence_scenarios(evidence, artifacts, commit, read_json)
    end
  end

  @doc false
  # documents/3 is the versions whose JSON documents `scenarios/5` reads for the same
  # `artifacts`, `stage_id` and `take_in`: each scenario's demo evidence, or, at a stage
  # with none, the demo script of each film or pictures.
  @spec documents([map], String.t(), integer | nil) :: [map]
  def documents(artifacts, stage_id, take_in) do
    artifacts = Artifacts.of_take_in(artifacts, take_in)

    case evidence(artifacts, stage_id) do
      [] ->
        for {artifact, _version} <- media(artifacts, stage_id),
            script = script(artifacts, artifact.name),
            script != nil,
            do: script

      evidence ->
        for {_name, version} <- evidence, do: version
    end
  end

  @doc false
  # queue/4 is the scenarios of the stage `stage_id` of the take in `take_in` (`scenarios/5`)
  # for `work_item`, whose `artifacts` are `Apiary.Artifacts.list/1`: the verified commit
  # is that of the stage's verification, and each JSON document is read from the store. The
  # artifact page of a scenario's film or pictures shows the list.
  @spec queue(map, [map], String.t(), integer | nil) :: [map]
  def queue(work_item, artifacts, stage_id, take_in) do
    {queue, _reads} = queue(work_item, artifacts, stage_id, take_in, %{})
    queue
  end

  @doc false
  # queue/5 is `queue/4` and `reads`, what the page read from the store before, by version
  # (`stored_json/3`, `verification_parts/3`): a version never changes, so each is read
  # once. It returns the scenarios and `reads` with what it read.
  @spec queue(map, [map], String.t(), integer | nil, map) :: {[map], map}
  def queue(work_item, artifacts, stage_id, take_in, reads) do
    {commit, reads} = verified_commit(work_item, artifacts, stage_id, take_in, reads)

    reads =
      artifacts
      |> documents(stage_id, take_in)
      |> Enum.reduce(reads, &stored_json(&2, &1.public_id, &1))

    {scenarios(artifacts, stage_id, take_in, commit, &Map.get(reads, {:json, &1.public_id})),
     reads}
  end

  # The commit that the stage's verification verified (`stage_verification/4`); nil for
  # none.
  defp verified_commit(_work_item, artifacts, stage_id, take_in, reads) do
    case stage_verification(artifacts, stage_id, take_in, reads) do
      {%{commit: commit}, reads} -> {commit, reads}
      {nil, reads} -> {nil, reads}
    end
  end

  @doc false
  # stage_verification/4 is the stage's verification, as `verification_parts/3` reads it:
  # the newest version of the verification `main` of `artifacts` made at the stage
  # `stage_id` that a run of the take in `take_in` wrote and that counts
  # (`Artifacts.of_take_in/2`, `Artifacts.newest_counted/1`), nil for none, and `reads`.
  @spec stage_verification([map], String.t(), integer | nil, map) :: {map | nil, map}
  def stage_verification(artifacts, stage_id, take_in, reads) do
    newest =
      for %{type: "verification", name: "main"} = artifact <-
            Artifacts.of_take_in(artifacts, take_in),
          versions = Enum.filter(artifact.versions, &(&1.stage_id == stage_id)),
          %{withdrawn: false, number: number} <- [Artifacts.newest_counted(%{versions: versions})],
          do: number

    case newest do
      [number] -> verification_parts(artifacts, number, reads)
      [] -> {nil, reads}
    end
  end

  @doc false
  # verification_parts/3 is the parts of version `number` of the verification `main` of
  # `artifacts` (`Apiary.Artifacts.list/1`), as `Verification.verification/1` reads its
  # JSON document, nil for none, the document read once per version in `reads`
  # (`stored_json/3`); it returns the parts and `reads`.
  @spec verification_parts([map], pos_integer, map) :: {map | nil, map}
  def verification_parts(artifacts, number, reads) do
    version =
      for %{type: "verification", name: "main"} = artifact <- artifacts,
          %{number: ^number} = version <- artifact.versions,
          reduce: nil,
          do: (_found -> version)

    case version do
      nil ->
        {nil, reads}

      version ->
        reads = stored_json(reads, version.public_id, version)
        {Verification.verification(reads[{:json, version.public_id}]), reads}
    end
  end

  @doc false
  # verifications/4 is the parts of each of `versions`, of the verification `main` of
  # `artifacts` (`verification_parts/3`), with its `version` and its `target`, `%{id:,
  # name:}`, nil for none, by the target's name; and `reads`. A version with no parts is
  # left out.
  @spec verifications([map], [map], Apiary.Accounts.Scope.t(), map) :: {[map], map}
  def verifications(artifacts, versions, scope, reads) do
    {read, reads} =
      Enum.flat_map_reduce(versions, reads, fn version, reads ->
        case verification_parts(artifacts, version.number, reads) do
          {%{} = parts, reads} -> {[Map.put(parts, :version, version)], reads}
          {nil, reads} -> {[], reads}
        end
      end)

    targets =
      Targets.by_ids(
        scope,
        for(%{version: %{run: %{target_id: id}}} when id != nil <- read, do: id)
      )

    shared =
      Runs.shared_paths(scope, for({_id, %{path: path}} when path != nil <- targets, do: path))

    {read
     |> Enum.map(&Map.put(&1, :target, target(targets[&1.version.run.target_id], shared)))
     |> Enum.sort_by(&(&1.target && &1.target.name)), reads}
  end

  defp target(nil, _shared), do: nil

  defp target(target, shared),
    do: %{id: target.public_id, name: TargetComponents.target_label(target, shared)}

  @doc false
  # stored_json/3 is `reads` with the JSON document of the version whose public id is `id`,
  # read once. A read the store could not do is not kept, so the next read tries again.
  @spec stored_json(map, String.t(), map) :: map
  def stored_json(reads, id, version) do
    key = {:json, id}

    case reads do
      %{^key => _read} ->
        reads

      _unread ->
        case Apiary.Stages.Artifacts.stored_json(version) do
          {:ok, decoded} -> Map.put(reads, key, decoded)
          {:error, :store_unavailable} -> reads
        end
    end
  end

  defp evidence(artifacts, stage_id) do
    for %{type: "demo-evidence"} = artifact <- artifacts,
        version = at_stage(artifact, stage_id),
        version != nil,
        do: {artifact.name, version}
  end

  # Whether `artifact` is the pictures of the locked checks, `screenshot` `checks`: proof of
  # a criterion, and never a scenario.
  defp checks?(artifact), do: match?(%{type: "screenshot", name: "checks"}, artifact)

  defp media(artifacts, stage_id) do
    for %{type: type} = artifact <- artifacts,
        type in @media,
        not checks?(artifact),
        version = at_stage(artifact, stage_id),
        version != nil,
        do: {artifact, version}
  end

  # The newest counted version of the demo script `name`, nil for none.
  defp script(artifacts, name) do
    case Enum.find(artifacts, &(&1.type == "demo-script" and &1.name == name)) do
      nil -> nil
      script -> Artifacts.newest_counted(script)
    end
  end

  defp evidence_scenarios(evidence, artifacts, commit, read_json) do
    for {name, version} <- evidence,
        %{"media" => %{"type" => type, "name" => media_name, "version" => number}} = data <-
          [read_json.(version)],
        is_nil(commit) or data["commit"] == commit,
        type in @media,
        artifact = Enum.find(artifacts, &(&1.type == type and &1.name == media_name)),
        media = artifact && Enum.find(artifact.versions, &(&1.number == number)),
        media != nil and not media.withdrawn and not Artifacts.cancelled?(media) do
      scenario(name, name, data, artifact, media)
    end
    |> ordered()
  end

  defp media_scenarios(artifacts, stage_id, read_json) do
    for {artifact, version} <- media(artifacts, stage_id) do
      data =
        case script(artifacts, artifact.name) do
          nil -> %{}
          script -> read_json.(script) || %{}
        end

      scenario("#{artifact.type}-#{artifact.name}", artifact.name, data, artifact, version)
    end
    |> ordered()
  end

  defp scenario(key, name, data, artifact, version) do
    name
    |> script_scenario(data)
    |> Map.merge(%{
      key: key,
      kind: if(artifact.type == "screenshot", do: :pictures, else: :film),
      artifact: artifact,
      version: version
    })
  end

  @doc false
  # script_scenario/2 is the scenario of the demo script `name` with the JSON document
  # `data`, as `scenario_steps/1` shows it: its number, title, steps and artifact name.
  @spec script_scenario(String.t(), map) :: map
  def script_scenario(name, data) do
    %{
      number: number(data["scenario"]) || number(name),
      title: text(data["title"]),
      steps:
        for(
          %{"title" => title} = step when is_binary(title) <- List.wrap(data["steps"]),
          do: %{title: title, expected: text(step["expected"])}
        ),
      artifact: %{name: name}
    }
  end

  # The newest version of `artifact` made at the stage that no cancelled run wrote and
  # that is no withdrawal; nil for none.
  defp at_stage(artifact, stage_id) do
    Enum.find(
      artifact.versions,
      &(&1.stage_id == stage_id and not &1.withdrawn and not Artifacts.cancelled?(&1))
    )
  end

  defp ordered(scenarios),
    do: Enum.sort_by(scenarios, &{is_nil(&1.number), &1.number, Artifacts.name_order(&1.key)})

  defp number("scenario-" <> number) do
    case Integer.parse(number) do
      {number, ""} -> number
      _other -> nil
    end
  end

  defp number(_name), do: nil

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: nil

  ## The frames' bodies

  attr :id, :string, required: true
  attr :criteria, :map, required: true, doc: "`Verification.criteria/1`"
  attr :feedback, :map, default: nil, doc: "`ApiaryWeb.WorkItemLive.Feedback.comment_button/1`"
  attr :version, :string, default: nil, doc: "the public id of the criteria's version"
  attr :frame, :string, default: nil, doc: "the DOM id of the output's frame"
  attr :changes, :list, default: [], doc: "`GateChanges.marked/1` of the version, at its gate"

  @doc false
  # criteria_body/1 is the frame of the acceptance criteria: the summary, then the table of
  # the criteria, Id, Criterion and Check, in the document's order, but for `changes`, those
  # that an approval would cover, which come first (`change_rank/1`), each with its changed
  # words and its mark; each id in upper case;
  # a removed criterion with its text struck through, the badge Removed and the reason,
  # and its check muted. Under 640 px the check moves under the criterion. Each row's DOM id
  # ends in the criterion's id, which an About line links to.
  def criteria_body(assigns) do
    changes = Map.new(assigns.changes, &{&1.id, &1})

    assigns =
      assign(assigns,
        rows:
          assigns.criteria.criteria
          |> Enum.map(&{&1, changes[&1.id]})
          |> Enum.sort_by(fn {_criterion, change} -> change_rank(change) end)
      )

    ~H"""
    <div id={@id} class="grid gap-4">
      <div :if={@criteria.summary} id={"#{@id}-summary"} class="text-[14px]/6">
        <WorkItemComponents.run_text value={@criteria} key={:summary} />
      </div>
      <div
        class="q-tbl overflow-x-auto rounded-box border border-line bg-base-100 shadow-xs"
        tabindex="0"
        role="region"
        aria-label={gettext("Acceptance criteria")}
      >
        <table class="table">
          <thead>
            <tr>
              <th scope="col">{gettext("Id")}</th>
              <th scope="col">{gettext("Criterion")}</th>
              <th scope="col" class="q-from-sm">{gettext("Check")}</th>
              <th :if={@feedback} scope="col" class="w-px">
                <span class="sr-only">{gettext("Comment")}</span>
              </th>
            </tr>
          </thead>
          <tbody id={"#{@id}-rows"}>
            <tr :for={{criterion, change} <- @rows} id={"#{@id}-#{criterion.id}"}>
              <td class={["whitespace-nowrap font-medium", criterion.removed && "text-muted"]}>
                {shown_id(criterion.id)}
              </td>
              <td class="whitespace-normal">
                <div :if={!change} class={criterion.removed && "text-muted line-through"}>
                  <WorkItemComponents.run_text value={criterion} key={:text} />
                </div>
                <div :if={change} class="wrap-anywhere">
                  <p><GateChanges.marked_words words={change.text} /></p>
                  <GateChanges.change_lines id={"#{@id}-#{criterion.id}"} change={change} />
                </div>
                <div
                  :if={criterion.removed && !change}
                  class="mt-1 flex flex-wrap items-center gap-1.5 text-[12.5px]/5 text-muted"
                >
                  <.badge>{gettext("Removed")}</.badge>
                  <div class="min-w-0">
                    <WorkItemComponents.run_text value={criterion} key={:removed} />
                  </div>
                </div>
                <div
                  :if={criterion.check && !check_with?(change)}
                  class="q-to-sm mt-1 text-[12.5px]/5 text-muted"
                >
                  {criterion.check}
                </div>
              </td>
              <td class={[
                "q-from-sm whitespace-normal text-[13px]/5",
                criterion.removed && "text-muted"
              ]}>
                {if !check_with?(change), do: criterion.check}
              </td>
              <td :if={@feedback} class="q-fb-cell">
                <Feedback.comment_button
                  :if={!criterion.removed}
                  id={"#{@id}-#{criterion.id}-comment"}
                  kind="criterion"
                  feedback={@feedback}
                  version={@version}
                  frame={@frame}
                  target={criterion.id}
                  words={shown_id(criterion.id)}
                />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  # Whether a changed criterion's check is with its change, or gone with the criterion.
  defp check_with?(nil), do: false
  defp check_with?(change), do: change.check != nil or change.kind == :removed

  attr :id, :string, required: true

  attr :verifications, :list,
    required: true,
    doc:
      "for each target a `Verification.with_proof/4` with its `version`, the newest " <>
        "acceptance `criteria` (`Verification.criteria/1`) and its `target`, `%{id:, " <>
        "name:}`, nil for none"

  attr :scope, :any, required: true
  attr :number, :integer, required: true

  attr :answers, :map,
    default: %{},
    doc: "by `{version's public id, criterion's id}`, the open question, `{number, path}`"

  attr :accepted, :string, default: nil, doc: "the member who accepted the escalation"
  attr :linked, :string, default: nil, doc: "the id of the criterion that the page's link opens"
  attr :linked_target, :string, default: nil, doc: "the id of its target, where the link has one"

  attr :opening, :boolean,
    default: false,
    doc: "whether the page now opens that link: its film plays, or its row comes into view"

  attr :feedback, :map, default: nil, doc: "`ApiaryWeb.WorkItemLive.Feedback.comment_button/1`"
  attr :criteria_version, :string, default: nil, doc: "the public id of the newest criteria"
  attr :frame, :string, default: nil, doc: "the DOM id of the output's frame"

  attr :changes, :list,
    default: [],
    doc: "`GateChanges.marked/1` of the newest criteria, at the stage's gate"

  @doc false
  # verification_body/1 is the verification frame's body: who accepted the escalation, then
  # each target's film and list (`verified/1`), with several under the target's name. The
  # row of the criterion `linked` is highlighted, in one of them (`linked/3`). A changed
  # criterion that no list has, such as a removed one, has its row in the first.
  def verification_body(assigns) do
    several? = length(assigns.verifications) > 1

    linked = linked(assigns.verifications, assigns.linked, assigns.linked_target)
    first = List.first(assigns.verifications)
    listed = for v <- assigns.verifications, row <- v.rows, do: row.criterion

    assigns =
      assign(assigns,
        shown:
          for verification <- assigns.verifications do
            %{
              id: if(several?, do: "#{assigns.id}-#{target_key(verification)}", else: assigns.id),
              verification: verification,
              linked: if(verification == linked, do: assigns.linked),
              unlisted:
                if(verification == first,
                  do: for(%{id: id} <- assigns.changes, id not in listed, do: unlisted_row(id)),
                  else: []
                )
            }
          end,
        several?: several?
      )

    ~H"""
    <div id={@id} class="grid gap-8">
      <p :if={@accepted} id={"#{@id}-accepted"} class="-mb-4 text-[12.5px]/5 text-muted">
        {gettext("Accepted as it is by %{member}", member: @accepted)}
      </p>
      <.verified
        :for={shown <- @shown}
        id={shown.id}
        verification={shown.verification}
        named={@several?}
        scope={@scope}
        number={@number}
        answers={@answers}
        linked={shown.linked}
        opening={@opening}
        feedback={@feedback}
        criteria_version={@criteria_version}
        frame={@frame}
        changes={@changes}
        unlisted={shown.unlisted}
      />
    </div>
    """
  end

  # The row of a criterion with no result.
  defp unlisted_row(id),
    do: %{criterion: id, state: nil, evidence: nil, stand_ins: [], proof: []}

  @doc false
  # row_id/3 is the DOM id of the row of `criterion` in the lists that `verification_body/1`
  # draws of `verifications` under the DOM id `id`: the first that has it, else the first.
  @spec row_id(String.t(), [map], String.t()) :: String.t()
  def row_id(id, [first | rest] = verifications, criterion) do
    result = linked(verifications, criterion, nil) || first
    "#{if(rest == [], do: id, else: "#{id}-#{target_key(result)}")}-matrix-#{criterion}"
  end

  @doc false
  # linked/3 is the one of `verifications` that a link to the criterion `criterion` opens:
  # that of the target `target`, else, for a link with none, the first with the criterion.
  # Nil where it does not have the criterion.
  @spec linked([map], String.t() | nil, String.t() | nil) :: map | nil
  def linked(verifications, criterion, target) do
    Enum.find(verifications, fn verification ->
      (target == nil or match?(%{target: %{id: ^target}}, verification)) and
        Enum.any?(verification.rows, &(&1.criterion == criterion))
    end)
  end

  @doc false
  # target_key/1 ends the DOM ids of the result of one of several targets.
  @spec target_key(map) :: String.t()
  def target_key(%{target: %{id: id}}), do: id
  def target_key(_verification), do: "none"

  attr :id, :string, required: true
  attr :verification, :map, required: true
  attr :named, :boolean, required: true
  attr :scope, :any, required: true
  attr :number, :integer, required: true
  attr :answers, :map, required: true
  attr :linked, :string, required: true
  attr :opening, :boolean, required: true
  attr :feedback, :map, required: true
  attr :criteria_version, :string, required: true
  attr :frame, :string, required: true
  attr :changes, :list, required: true
  attr :unlisted, :list, required: true

  # A target's result: its film (`Verification.film/1`), where the proof has one, then each
  # criterion of the matrix, those that are not met first, then those for a person to
  # judge, then `changes`, those that an approval would cover (`change_rank/1`), each with
  # its changed words and its mark, then those that are met, each group in the matrix's
  # order: its id in upper case
  # and its text from the newest acceptance criteria, its state, and a link to each moment
  # of the film that shows it. Its observed line shows where it has no moment or is not met.
  # A met row whose every check used a stand-in for an outside system says so in its badge,
  # and in a line with the systems' names.
  # A file that is not in the film has a link to its version's page. A row whose criterion
  # has an open question links to it ("Answer question 4.").
  #
  # The `VerifyFilm` hook plays the film from a moment (`data-at`), and from the first
  # moment of the criterion `linked` when the page opens the link (`data-open-at`); a linked
  # row with no moment is scrolled to by the `RevealRow` hook (`data-reveal`). A later
  # result sets neither, so it does not play or scroll, also where the page builds the film
  # and the list again. Without a film the `VerifyFilm` hook stays, and clears its highlight.
  # A row's id has the criterion's, as the highlight that the hook sets is kept by it, and a
  # new result can change the order.
  defp verified(assigns) do
    %{verification: verification, linked: linked, opening: opening} = assigns
    film = Verification.film(verification)
    changes = Map.new(assigns.changes, &{&1.id, &1})

    rows =
      for row <-
            Enum.sort_by(verification.rows ++ assigns.unlisted, fn row ->
              rank(row.state, changes[row.criterion])
            end) do
        moments = Verification.moments(row, film)

        Map.merge(row, %{
          answer: assigns.answers[{verification.version.public_id, row.criterion}],
          change: changes[row.criterion],
          moments: moments,
          files:
            row.proof
            |> Enum.reject(&Verification.film?(&1, film))
            |> Enum.uniq_by(
              &{&1.kind, &1.version.public_id, &1.kind == :file && &1.file.filename}
            )
        })
      end

    open_at =
      opening && Enum.find_value(rows, &(&1.criterion == linked && List.first(&1.moments)))

    assigns =
      assign(assigns,
        film: film,
        rows: rows,
        open_at: open_at,
        reveal: opening && linked && !open_at
      )

    ~H"""
    <section
      id={"#{@id}-verified"}
      phx-hook="VerifyFilm"
      data-open-at={@open_at}
      aria-labelledby={@named && "#{@id}-target"}
      class="grid min-w-0 gap-4"
    >
      <h3 :if={@named} id={"#{@id}-target"} class="flex flex-wrap items-baseline gap-x-2 pt-2">
        <span :if={@verification.target} class="text-sm font-semibold break-all">
          {@verification.target.name}
        </span>
        <span class="text-[12.5px]/5 font-normal text-muted">
          {gettext("Version %{version}", version: Format.number(@verification.version.number))}
        </span>
        <Feedback.comment_button
          :if={@feedback}
          id={"#{@id}-comment"}
          kind="output"
          feedback={@feedback}
          version={@verification.version.public_id}
          frame={@frame}
          words={target_words(@verification)}
          class="ml-auto self-center"
        />
      </h3>
      <.film :if={@film} id={"#{@id}-film"} film={@film} scope={@scope} number={@number} />
      <ul
        id={"#{@id}-matrix"}
        phx-hook="RevealRow"
        data-reveal={@reveal && "true"}
        class="q-verify-list divide-y divide-base-300 rounded-box border border-line bg-base-100 shadow-xs"
        aria-label={gettext("Acceptance criteria")}
      >
        <li
          :for={row <- @rows}
          id={"#{@id}-matrix-#{row.criterion}"}
          class={[
            "min-w-0 px-4 py-3 first:rounded-t-box last:rounded-b-box",
            row.criterion == @linked && "q-ruled"
          ]}
          aria-current={row.criterion == @linked && "true"}
        >
          <p id={"#{@id}-matrix-#{row.criterion}-criterion"} class="min-w-0 text-[14px]/6">
            <.criterion
              id={row.criterion}
              criteria={@verification.criteria}
              change={row.change}
            />
          </p>
          <div class="q-verify-result">
            <div class="q-verify-state">
              <.state_badge :if={row.state} state={row.state} stand_ins={row.stand_ins} />
              <.link
                :if={row.answer}
                id={"#{@id}-matrix-#{row.criterion}-answer"}
                href={elem(row.answer, 1)}
                class="q-link whitespace-nowrap text-[13px]/5"
              >
                {answer_words(elem(row.answer, 0))}
              </.link>
            </div>
            <div
              :if={row.moments != [] or row.files != []}
              id={"#{@id}-matrix-#{row.criterion}-proof"}
              class="q-verify-proof text-[14px]/6"
            >
              <button
                :for={{at, n} <- Enum.with_index(row.moments)}
                type="button"
                data-at={at}
                aria-label={n > 0 && watch_words(at)}
                aria-describedby={"#{@id}-matrix-#{row.criterion}-criterion"}
                class="q-link tabular-nums"
              >
                {if n == 0, do: watch_words(at), else: moment(at)}
              </button>
              <.proof
                :for={proof <- row.files}
                proof={proof}
                describedby={"#{@id}-matrix-#{row.criterion}-criterion"}
                scope={@scope}
                number={@number}
              />
            </div>
          </div>
          <div
            :if={observed?(row) or row.stand_ins != [] or row.change}
            class="q-verify-observed min-w-0 text-[13px]/5 text-muted"
          >
            <GateChanges.change_lines
              :if={row.change}
              id={"#{@id}-matrix-#{row.criterion}"}
              change={row.change}
            />
            <div :if={observed?(row)} id={"#{@id}-matrix-#{row.criterion}-observed"}>
              <WorkItemComponents.run_text value={row} key={:evidence} />
            </div>
            <p
              :if={row.stand_ins != []}
              id={"#{@id}-matrix-#{row.criterion}-stand-ins"}
              class="wrap-anywhere"
            >
              {gettext("Not tested with the real %{systems}.",
                systems: SourceComponents.joined(row.stand_ins, :or)
              )}
            </p>
          </div>
          <Feedback.comment_button
            :if={@feedback && live?(@verification.criteria, row.criterion)}
            id={"#{@id}-matrix-#{row.criterion}-comment"}
            kind="criterion"
            feedback={@feedback}
            version={@criteria_version}
            frame={@frame}
            target={row.criterion}
            words={shown_id(row.criterion)}
          />
        </li>
      </ul>
    </section>
    """
  end

  # Whether the row shows its observed line: it has no moment in the film, or is not met.
  defp observed?(row), do: row.evidence != nil and (row.moments == [] or row.state == :not_met)

  # Whether the criterion `id` is in `criteria` and not removed, so a comment can be on it.
  defp live?(%{criteria: criteria}, id), do: Enum.any?(criteria, &(&1.id == id and !&1.removed))
  defp live?(_criteria, _id), do: false

  # The result of one of several targets, as a comment's button names it.
  defp target_words(%{target: %{name: name}}), do: name
  defp target_words(_verification), do: WorkItemComponents.output_heading("verification")

  # The place of a row by its state, a changed one after those for a person to judge.
  defp rank(:not_met, _change), do: 0
  defp rank(state, change) when state in [:met, nil], do: 2 + change_rank(change)
  defp rank(_person, _change), do: 1

  # The place of a criterion by its change: changed, new, removed, then the rest.
  defp change_rank(%{kind: :added}), do: 1
  defp change_rank(%{kind: :removed}), do: 2
  defp change_rank(%{}), do: 0
  defp change_rank(nil), do: 3

  attr :id, :string, required: true
  attr :film, :map, required: true, doc: "`Verification.film/1`"
  attr :scope, :any, required: true
  attr :number, :integer, required: true

  # The film, and under it the line of its captions at the moment it shows, which the
  # `VerifyFilm` hook writes: the captions beside the film with its name, else the first.
  # The ids have the version's, so a newer film takes the place of this one.
  defp film(assigns) do
    %{file: file, version: version} = assigns.film
    captions = Enum.filter(version.files, &(&1.content_type == @subtitles))
    named = &(Path.rootname(&1.filename) == Path.rootname(file.filename))

    assigns =
      assign(assigns,
        id: "#{assigns.id}-#{version.public_id}",
        captions: Enum.find(captions, List.first(captions), named),
        path: &ArtifactComponents.file_path(assigns.scope, assigns.number, version.public_id, &1)
      )

    ~H"""
    <figure id={@id} class="grid min-w-0 gap-2">
      <video
        id={"#{@id}-video"}
        controls
        playsinline
        preload="metadata"
        class="q-verify-film w-full rounded-field bg-black"
        aria-label={@film.file.filename}
      >
        <source src={@path.(@film.file)} type={@film.file.content_type} />
        <track
          :if={@captions}
          kind="captions"
          label={@captions.filename}
          src={@path.(@captions)}
        />
      </video>
      <figcaption
        :if={@captions}
        id={"#{@id}-step"}
        phx-update="ignore"
        aria-live="polite"
        class="min-h-5 text-[13px]/5"
      >
      </figcaption>
    </figure>
    """
  end

  attr :proof, :map, required: true, doc: "a proof of `Verification.with_proof/4`"
  attr :describedby, :string, required: true
  attr :scope, :any, required: true
  attr :number, :integer, required: true

  # A file that shows a criterion's result and is not in the film: a film, a link to the
  # page of its version; a picture, a link to it on that page; any other file, a download.
  defp proof(%{proof: %{kind: :film}} = assigns) do
    ~H"""
    <.link
      navigate={ArtifactComponents.version_path(@scope, @number, @proof.version.public_id)}
      aria-describedby={@describedby}
      class="q-link"
    >
      {gettext("Watch")}
    </.link>
    """
  end

  defp proof(%{proof: %{kind: :picture}} = assigns) do
    ~H"""
    <.link
      navigate={ArtifactComponents.picture_path(@scope, @number, @proof.version, @proof.file)}
      aria-describedby={@describedby}
      class="q-link"
    >
      {gettext("Picture")}
    </.link>
    """
  end

  defp proof(assigns) do
    ~H"""
    <a
      href={ArtifactComponents.file_path(@scope, @number, @proof.version.public_id, @proof.file)}
      download={@proof.file.filename}
      aria-describedby={@describedby}
      class="q-link break-all"
    >
      {@proof.file.filename}
    </a>
    """
  end

  defp watch_words(at), do: gettext("Watch at %{time}", time: moment(at))

  @doc false
  # moment/1 is `at`, seconds from the start of a film, as a player shows them: "1:12", and
  # from one hour "1:02:03".
  @spec moment(number) :: String.t()
  def moment(at) do
    seconds = trunc(at)
    {hours, minutes} = seconds |> div(60) |> then(&{div(&1, 60), rem(&1, 60)})
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    last = pad.(rem(seconds, 60))
    if hours > 0, do: "#{hours}:#{pad.(minutes)}:#{last}", else: "#{minutes}:#{last}"
  end

  attr :id, :string, required: true
  attr :criteria, :map, default: nil
  attr :change, :map, default: nil

  # A criterion of the matrix: its id in upper case, then its text from
  # the newest acceptance criteria, where they have that id, with its changed words.
  defp criterion(%{change: %{}} = assigns) do
    ~H"""
    <span class="font-medium">{shown_id(@id)}</span>
    <GateChanges.marked_words words={@change.text} />
    """
  end

  defp criterion(assigns) do
    assigns = assign(assigns, :text, Verification.criterion_text(assigns.criteria, assigns.id))

    ~H"""
    <span class="font-medium">{shown_id(@id)}</span>{if @text, do: " "}<.rich text={
      Markdown.inline(@text)
    } />
    """
  end

  # The words of a matrix row's link to the open question about its criterion, in the words
  # of a verdict point's: "Answer question 4.".
  defp answer_words(number),
    do:
      gettext("Answer %{question}.",
        question: gettext("question %{number}", number: ApiaryWeb.Format.number(number))
      )

  attr :state, :any, required: true
  attr :stand_ins, :list, required: true, doc: "`stand_ins` of `Verification.verification/1`"

  defp state_badge(%{state: :met, stand_ins: [_ | _]} = assigns),
    do: ~H|<.badge color="success" dot>{gettext("Met with a stand-in")}</.badge>|

  defp state_badge(%{state: :met} = assigns),
    do: ~H|<.badge color="success" dot>{gettext("Met")}</.badge>|

  defp state_badge(%{state: :not_met} = assigns),
    do: ~H|<.badge color="error" dot>{gettext("Not met")}</.badge>|

  defp state_badge(%{state: :person} = assigns),
    do: ~H|<.badge color="warning" dot>{gettext("Yours to judge")}</.badge>|

  defp state_badge(assigns), do: ~H|<.badge>{@state}</.badge>|

  attr :id, :string, required: true
  attr :scenario, :map, required: true, doc: "`script_scenario/2`"

  @doc false
  # scenario_steps/1 is a scenario's title and its steps, each with its expected result, for
  # a changed demo script on the tab of a stage.
  def scenario_steps(assigns) do
    ~H"""
    <h3 id={"#{@id}-h"} class="q-xp-sec-t"><.rich text={scenario_title(@scenario)} /></h3>
    <ul :if={@scenario.steps != []} id={"#{@id}-steps"} class="grid gap-2 text-[13px]/5">
      <li :for={{step, i} <- Enum.with_index(@scenario.steps, 1)} class="grid gap-0.5">
        <span><.rich text={step_title(i, step)} /></span>
        <span :if={step.expected} class="text-[12.5px]/5 text-muted">
          <.rich text={rich_gettext("Expected: %{result}", result: Markdown.inline(step.expected))} />
        </span>
      </li>
    </ul>
    """
  end

  @doc false
  # pictures/1 is a pictures scenario's pictures, `{file, step, number}`: for each step, the
  # image whose name ends in `-step-<number>.<extension>`, else the image at the step's
  # place; with no steps, each image in name order, with no step.
  @spec pictures(map) :: [{map, map | nil, pos_integer}]
  def pictures(%{steps: [], version: version}) do
    for {file, i} <- Enum.with_index(images(version), 1), do: {file, nil, i}
  end

  def pictures(%{steps: steps, version: version}) do
    images = images(version)

    for {step, i} <- Enum.with_index(steps, 1),
        file =
          Enum.find(images, &(&1.filename =~ ~r/-step-#{i}\.[a-z]+$/)) || Enum.at(images, i - 1),
        file != nil,
        do: {file, step, i}
  end

  defp images(version), do: Enum.filter(version.files, &(&1.content_type in @images))

  @doc false
  # scenario_title/1 is a scenario's heading: "Scenario 2: Voucher line on a phone", else
  # its title, else its artifact's name, as rich text (`Markdown.inline/1`).
  @spec scenario_title(map) :: term
  def scenario_title(%{number: number, title: title})
      when is_integer(number) and is_binary(title),
      do:
        rich_gettext("Scenario %{number}: %{title}",
          number: Integer.to_string(number),
          title: Markdown.inline(title)
        )

  def scenario_title(%{title: title}) when is_binary(title), do: Markdown.inline(title)
  def scenario_title(%{artifact: artifact}), do: artifact.name

  @doc false
  # step_title/2 is step `i` of a scenario in words, as rich text: "Step 2: Reload the page".
  @spec step_title(pos_integer, %{title: String.t()}) :: term
  def step_title(i, %{title: title}),
    do:
      rich_gettext("Step %{number}: %{title}",
        number: Integer.to_string(i),
        title: Markdown.inline(title)
      )
end

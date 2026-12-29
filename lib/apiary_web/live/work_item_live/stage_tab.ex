defmodule ApiaryWeb.WorkItemLive.StageTab do
  # The work item page's stage tabs and what each one lists, from what the page already read,
  # with no further read. A stage has a tab where it runs a workflow and has a run or is
  # the current stage, whatever its name, and where the runner passed the stage over whole
  # (`flow.stage_skips`). A tab's key is the stage's id, a stage keeps its id
  # for good, except for the stage that runs Explore's workflow, whose key is `:explore`.
  #
  # `view/3` filters only what the page draws. The page's moves read `item.run`, the
  # latest run of the take in, whatever the stage (`Apiary.WorkItems.Moves`), so a filter
  # never reaches it. With no stage card (`flow` nil) nothing is filtered.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  alias Apiary.Artifacts
  alias Apiary.Stages.Runner
  alias ApiaryWeb.WorkItemLive.{StageComponents, VerifyTab}

  # tabs/2 is the tabs of `flow` in the process version's order, with every run the page
  # read, of any take in: `%{id:, key:, name:, types:}`, `types` the stage's output types.
  @spec tabs(map, [map]) :: [map]
  def tabs(flow, runs) do
    ran = MapSet.new(runs, &stage_of(&1, flow))
    passed_over = MapSet.new(Map.get(flow, :stage_skips, []), & &1.stage_id)

    for stage <- flow.stages,
        MapSet.member?(passed_over, stage.id) or
          (Runner.workflows(%{"sequence" => stage.sequence}) != [] and
             (stage.id == flow.stage.id or MapSet.member?(ran, stage.id))) do
      %{id: stage.id, key: key(flow, stage.id), name: stage.name, types: stage.outputs}
    end
  end

  # key/2 is the key of the tab of the stage `id`.
  @spec key(map, String.t()) :: :explore | String.t()
  def key(%{explore_id: id}, id), do: :explore
  def key(_flow, id), do: id

  # tab/2 is the tab with the key `key` of `flow`'s tabs; nil for none.
  @spec tab(map, term) :: map | nil
  def tab(%{tabs: tabs}, key), do: Enum.find(tabs, &(&1.key == key))

  # current/1 is the key of the current stage's tab; nil where it has none.
  @spec current(map) :: :explore | String.t() | nil
  def current(flow) do
    case tab(flow, key(flow, flow.stage.id)) do
      %{key: key} -> key
      nil -> nil
    end
  end

  # proposal/1 is the key of the tab of the first stage with a `proposal` output, by its
  # outputs and not by its name; nil where that stage has no tab, or no stage has one.
  @spec proposal(map) :: :explore | String.t() | nil
  def proposal(flow) do
    case Enum.find(flow.stages, &("proposal" in &1.outputs)) do
      %{id: id} ->
        case tab(flow, key(flow, id)) do
          %{key: key} -> key
          nil -> nil
        end

      nil ->
        nil
    end
  end

  # record?/2 is whether a stage's tab has the record block (`foot_record/1`), with the
  # stage's `runs` and its `artifacts`. Every tab has it but during a first run with no
  # output, and but where the stage has no run and no artifact, which would leave it
  # empty.
  @spec record?([map], [map]) :: boolean
  def record?([], artifacts), do: artifacts != []

  def record?([%{place: place}], []) when place in [:queued, :running], do: false

  def record?(_runs, _artifacts), do: true

  # folded?/4 is whether a tab's runs fold lists every run of `flow` (`flow.runs`, the
  # stage runs of the take in), with `run`, the take in's latest run, and `earlier_runs`
  # and `artifacts` as `view/3` reads them. Explore's tab lists each of Explore's runs; a
  # later stage's tab lists that stage's runs where it has the record block (`record?/3`).
  # A run whose stage has no tab is in no fold. True with no run.
  @spec folded?(map, map | nil, [map], [map]) :: boolean
  def folded?(flow, run, earlier_runs, artifacts) do
    records = earlier_runs ++ List.wrap(run && run[:workspace_id] && run)
    Enum.all?(flow.runs, &folded_run?(&1, flow, records, artifacts))
  end

  defp folded_run?(run, flow, records, artifacts) do
    stage = Enum.find(flow.stages, &(&1.id == stage_of(run, flow)))

    if stage && tab(flow, key(flow, stage.id)) do
      runs = runs(flow, stage, records)

      Enum.any?(runs, &(&1.attempt == run.attempt)) and
        (stage.id == flow.explore_id or record?(runs, artifacts(flow, stage, artifacts)))
    else
      false
    end
  end

  # view/3 is what the tab `tab` draws of `read` (`item`, `earlier_runs`, `earlier_take_ins`,
  # `questions`, `questions_version`, `review_comments`, `artifacts`):
  #
  #   * `stage`: the tab's stage, on a stage tab, else nil;
  #   * `runs`: the stage's runs of the take in, oldest first;
  #   * `proposal_version`: on the tab of the stage after Explore's, passed over whole, the
  #     number of the proposal version that Explore's approval lists (`proposal_version/3`),
  #     else nil;
  #   * `passed_over`: the record of the runner passing the stage over whole in the take in
  #     (`Apiary.Stages.stage_skips/1`), nil for none;
  #   * `take_ins`: the earlier take ins with the stage's runs, each with its
  #     `place` among all of them, from 1;
  #   * `questions`: the questions that the Questions tab groups under the stage, whether open
  #     or closed (`question_groups/3`); `waiting`, whether the tab is the current stage's
  #     and a question is open, of any stage;
  #   * `questions_version`, `review_comments`, `artifacts` and `index`, each of the stage;
  #   * `wrote`: the versions the stage's runs wrote, for the summary of its runs
  #     (`wrote/3`), [] for no stage;
  #   * `recorded`: the demo video and picture versions each of `runs` wrote (`recorded/2`);
  #   * `sessions`: %{}, for the caller to set to the sessions of the runs that
  #     `Apiary.Stages.shared_sequences/1` selects (`Apiary.Stages.run_sessions/1`);
  #   * `sequences`: %{}, for the caller to set to those runs' stage sequences;
  #   * `foot`: on Explore's tab at a later stage, the record block of Explore's runs.
  #
  # On the Ticket tab, the Questions tab and the Thread, `review_comments` are the current
  # stage's, and `questions` are all of them. A version
  # with no stage belongs to Explore, as a run with none does.
  @spec view(atom | String.t(), map | nil, map) :: map
  def view(_tab, nil, read) do
    %{
      stage: nil,
      runs: [],
      passed_over: nil,
      proposal_version: nil,
      take_ins: read.earlier_take_ins,
      questions: read.questions,
      waiting: nil,
      questions_version: read.questions_version,
      review_comments: read.review_comments,
      artifacts: read.artifacts,
      index: [],
      wrote: [],
      recorded: %{},
      sessions: %{},
      sequences: %{},
      foot: nil
    }
  end

  def view(tab, flow, read) when tab in [:ticket, :questions, :thread] do
    artifacts = artifacts(flow, flow.stage, read.artifacts)

    flow
    |> view(read.item.run, nil, read)
    |> Map.put(:review_comments, comments(flow, flow.stage, read.review_comments, artifacts))
  end

  def view(tab, flow, read) do
    stage = Enum.find(flow.stages, &(key(flow, &1.id) == tab))
    view(flow, read.item.run, stage, read)
  end

  defp view(_flow, _run, nil, read) do
    %{
      stage: nil,
      runs: read.earlier_runs,
      passed_over: nil,
      proposal_version: nil,
      take_ins: read.earlier_take_ins,
      questions: read.questions,
      waiting: nil,
      questions_version: read.questions_version,
      review_comments: read.review_comments,
      artifacts: read.artifacts,
      index: [],
      wrote: [],
      recorded: %{},
      sessions: %{},
      sequences: %{},
      foot: nil
    }
  end

  defp view(flow, run, stage, read) do
    runs = runs(flow, stage, read.earlier_runs ++ List.wrap(run && run[:workspace_id] && run))
    artifacts = artifacts(flow, stage, read.artifacts)
    explore? = stage.id == flow.explore_id
    passed_over = passed_over(flow, stage, runs)

    %{
      stage: stage,
      runs: runs,
      passed_over: passed_over,
      proposal_version: proposal_version(flow, stage, passed_over),
      take_ins: take_ins(flow, stage, read.earlier_take_ins),
      questions: questions(flow, stage, read.questions),
      waiting: waiting?(flow, stage, read.questions),
      questions_version: version_of(artifacts, "questions"),
      review_comments: comments(flow, stage, read.review_comments, artifacts),
      artifacts: artifacts,
      index: index(flow.index, artifacts),
      wrote: wrote(stage, runs, read.artifacts),
      recorded: recorded(runs, read.artifacts),
      sessions: %{},
      sequences: %{},
      foot: if(explore? and not flow.at_explore, do: %{runs: runs, latest: nil, pieces: nil})
    }
  end

  # The demo videos and pictures each of `runs` wrote (`VerifyTab.media/0`), by the run's
  # public id: its versions of each type that are not withdrawn, oldest first, as
  # `%{kind:, at:, count:}`, `count` 1 for a video and the number of files for a picture.
  defp recorded(runs, artifacts) do
    ids = for %{id: id} when is_binary(id) <- runs, into: MapSet.new(), do: id

    for %{type: type} = artifact <- artifacts,
        type in VerifyTab.media(),
        version <- artifact.versions,
        not version.withdrawn,
        id = run_id(version),
        MapSet.member?(ids, id) do
      {kind, count} =
        if type == "screenshot", do: {:pictures, length(version.files)}, else: {:videos, 1}

      {id, %{kind: kind, at: version.inserted_at, count: count}}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, items} -> {id, Enum.sort_by(items, & &1.at, DateTime)} end)
  end

  # The newest version of each of the stage's output types, of the artifact named `main`,
  # that one of `runs` wrote, as `%{type, version}` in the stage's order. A version that
  # does not count counts for none, as for the gate
  # (`Apiary.Artifacts.cancelled?/1`). The gate may show a higher version than this, such
  # as a change or an earlier take in's (`frames/1`).
  defp wrote(stage, runs, artifacts) do
    ids = for %{id: id} when is_binary(id) <- runs, into: MapSet.new(), do: id

    for type <- stage.outputs,
        number = newest_wrote(artifacts, type, ids),
        number != nil,
        do: %{type: type, version: number}
  end

  defp newest_wrote(artifacts, type, ids) do
    for(
      %{type: ^type, name: "main"} = artifact <- artifacts,
      version <- artifact.versions,
      MapSet.member?(ids, run_id(version)),
      not Artifacts.cancelled?(version),
      do: version.number
    )
    |> Enum.max(fn -> nil end)
  end

  # The public id of the registered run that wrote `version`, nil for a version with none.
  defp run_id(%{run: %{run: %{public_id: id}}}), do: id
  defp run_id(_version), do: nil

  # The record of the runner passing `stage` over whole, while the work item is not in the
  # stage and the stage has no run: a person's move into it later runs it after all.
  defp passed_over(flow, stage, runs) do
    if stage.id != flow.stage.id and runs == [],
      do: Enum.find(Map.get(flow, :stage_skips, []), &(&1.stage_id == stage.id))
  end

  # The number of the proposal version that an approval at Explore's gate lists, for the tab
  # of the stage after Explore's (`next_stage/1`) that the runner passed over whole; nil for
  # any other stage, for a stage that ran, and where Explore's approval lists no proposal.
  defp proposal_version(flow, %{id: stage_id}, passed_over) when passed_over != nil do
    if match?(%{id: ^stage_id}, next_stage(flow)) do
      Enum.find_value(Map.get(flow, :index, []), fn
        %{type: "proposal", name: "main", approved: number, approval: %{stage_id: id}}
        when is_integer(number) and id == flow.explore_id ->
          number

        _artifact ->
          nil
      end)
    end
  end

  defp proposal_version(_flow, _stage, _passed_over), do: nil

  @doc "next_stage/1 is the stage of the process after the one a take in enters, nil for none."
  @spec next_stage(map) :: map | nil
  def next_stage(flow) do
    Map.get(flow, :stages, []) |> Enum.drop_while(&(&1.id != flow.explore_id)) |> Enum.at(1)
  end

  @doc """
  next_stage_run/1 is the first stage after the one a take in enters that the runner did
  not pass over whole in the take in (`flow.stage_skips`), nil for none.
  """
  @spec next_stage_run(map) :: map | nil
  def next_stage_run(flow) do
    passed_over = MapSet.new(Map.get(flow, :stage_skips, []), & &1.stage_id)

    Map.get(flow, :stages, [])
    |> Enum.drop_while(&(&1.id != flow.explore_id))
    |> Enum.drop(1)
    |> Enum.find(&(&1.id not in passed_over))
  end

  @doc """
  gate_passed?/3 is whether the gate of `stage` has passed for the work item `row`: the
  work item went on past the stage (`flow.stages`, `at: :done`), the stage ran (not
  passed over whole), and an approval at its gate passed it in the take in
  (`Apiary.Stages.gate_approved?/2`), not a member's move. Only a gate that needs no
  member (`kind` `none`) says it approved, so any other reads nothing and is false.
  """
  @spec gate_passed?(map, map, struct) :: boolean
  def gate_passed?(flow, %{gate: %{"kind" => "none"}} = stage, row) do
    Enum.any?(
      Map.get(flow, :stages, []),
      &(&1.id == stage.id and &1[:at] == :done and &1[:not_run] != true)
    ) and Apiary.Stages.gate_approved?(row, stage.id)
  end

  def gate_passed?(_flow, _stage, _row), do: false

  @doc """
  runs_on_track?/2 is whether `stage` has a workflow entry that runs on the track the work
  item is on (`flow.track`, `Apiary.Stages.track/1`): an entry, in a loop or not, whose
  conditions on a track are all met. For a work item on a track it is false where every workflow entry of the stage
  has a condition on the track that is not met, and where the stage has no workflow entry.
  For a work item on no track it is true. Only the conditions on a track count here: the
  page does not read which inputs count, so a condition on an input stops no entry.
  """
  @spec runs_on_track?(map, map) :: boolean
  def runs_on_track?(%{track: %{id: track}}, stage) do
    facts = %{track: track}

    stage.sequence
    |> Enum.flat_map(fn
      %{"loop" => %{"body" => body}} = loop -> if held?(loop, facts), do: [], else: body
      entry -> [entry]
    end)
    |> Enum.any?(&(is_binary(&1["workflow"]) and not held?(&1, facts)))
  end

  def runs_on_track?(_flow, _stage), do: true

  # Whether a condition on a track of `item` holds it back with `facts`.
  defp held?(item, facts) do
    on_track = fn {_key, condition} -> is_map(condition) and is_binary(condition["track"]) end

    item
    |> Map.take(["when", "unless"])
    |> Enum.filter(on_track)
    |> Map.new()
    |> Runner.unmet(facts)
    |> Kernel.!=(nil)
  end

  @doc """
  track_line/1 is the track the work item is on and where an approval put it there:
  `%{name:, gate:}`, `gate` the name of the stage whose gate the approval passed, nil where
  no approval that the stages passed over whole record made it (a move forward, or a stage
  that no track skipped); nil for a work item on no track.
  """
  @spec track_line(map) :: %{name: String.t(), gate: String.t() | nil} | nil
  def track_line(%{track: %{id: id, name: name}} = flow) do
    gate =
      Enum.find_value(Map.get(flow, :stage_skips, []), fn
        %{approved: %{kind: :approve, track_id: ^id, stage_id: stage_id}} ->
          Enum.find_value(flow.stages, &(&1.id == stage_id && &1.name))

        _skip ->
          nil
      end)

    %{name: name, gate: gate}
  end

  def track_line(_flow), do: nil

  # The stage of a run, a question or a version: one with none belongs to Explore.
  defp stage_of(row, flow), do: Map.get(row, :stage_id) || flow.explore_id

  defp runs(flow, stage, runs), do: Enum.filter(runs, &(stage_of(&1, flow) == stage.id))

  defp take_ins(flow, stage, take_ins) do
    for {take_in, place} <- Enum.with_index(take_ins, 1),
        runs = runs(flow, stage, take_in.runs),
        runs != [] do
      take_in |> Map.put(:runs, runs) |> Map.put(:place, place)
    end
  end

  # The questions of `stage`: those that the Questions tab groups under it, in every state
  # (`ApiaryWeb.WorkItemComponents.question_groups/3`). A question of a stage that the
  # process no longer has is Explore's, as a run with no stage is.
  defp questions(flow, stage, questions) do
    known = MapSet.new(flow.stages, & &1.id)

    Enum.filter(questions, fn question ->
      group = if MapSet.member?(known, question[:stage_id]), do: question.stage_id
      (group || flow.explore_id) == stage.id
    end)
  end

  # Whether the current stage's tab has the questions open: some question is open, of any
  # stage. The form of the Open questions frame, on this tab and on the Questions tab,
  # then has the decisions of the current stage, so the tab's Decisions frame is empty.
  defp waiting?(flow, stage, questions),
    do: stage.id == flow.stage.id and Enum.any?(questions, &(&1.state == :open))

  # Explore's tab lists the review comments on the proposal; it and a stage's tab those on a
  # version of its outputs made at the stage, among the stage's `artifacts`, each with its
  # target (`:target`), as its card shows it. A review comment on the whole round of a run
  # is on the tab of the stage that run ran at.
  defp comments(flow, stage, comments, artifacts) do
    made =
      for a <- artifacts, v <- a.versions, into: MapSet.new(), do: {a.type, a.name, v.number}

    for comment <- comments, comment_at?(comment, flow, stage, made) do
      if is_integer(comment[:run]) or stage.id == flow.explore_id,
        do: comment,
        else: Map.put(comment, :target, StageComponents.type_words(comment.artifact))
    end
  end

  defp comment_at?(%{run: run} = comment, flow, stage, _made) when is_integer(run),
    do: stage_of(comment, flow) == stage.id

  defp comment_at?(%{artifact: type}, %{explore_id: id}, %{id: id}, _made)
       when type in [nil, "proposal"],
       do: true

  defp comment_at?(comment, _flow, stage, made),
    do:
      comment[:artifact] in Map.get(stage, :outputs, []) and
        MapSet.member?(
          made,
          {comment[:artifact], comment[:name] || "main", comment[:version]}
        )

  # The artifacts with a version made at the stage, each with those versions.
  defp artifacts(flow, stage, artifacts) do
    for artifact <- artifacts,
        versions = Enum.filter(artifact.versions, &(stage_of(&1, flow) == stage.id)),
        versions != [] do
      %{artifact | versions: versions}
    end
  end

  defp version_of(artifacts, type) do
    artifacts
    |> Enum.filter(&(&1.type == type and &1.name == "main"))
    |> Enum.flat_map(& &1.versions)
    |> Enum.map(& &1.number)
    |> Enum.max(fn -> nil end)
  end

  # The approval marks of the artifacts the tab lists.
  defp index(index, artifacts) do
    shown = MapSet.new(artifacts, &{&1.type, &1.name})
    Enum.filter(index, &MapSet.member?(shown, {&1.type, &1.name}))
  end

  # frames/1 is the output frames of the tab of a stage with no `verification` output: one
  # for each version an approval of the stage records (`Apiary.Stages.gate_frames/3`), in
  # that order but for a mockup's, which come first, as `%{type:, name:, version:,
  # version_id:, open:, kind:}`, the first one `open`, and after a mockup's the first other
  # one `open` too. `version` is the version's number, `version_id` its public id and `kind`
  # `:output`. The review comments, the document a review comment is written to, have no
  # frame.
  @spec frames([map]) :: [map]
  def frames(recorded) do
    {mockups, others} =
      recorded
      |> Enum.reject(&(&1.type == "review-comments"))
      |> Enum.split_with(&(&1.type == "mockup"))

    first_other = length(mockups)

    (mockups ++ others)
    |> Enum.with_index()
    |> Enum.map(fn {%{type: type, name: name, version: version}, place} ->
      %{
        type: type,
        name: name,
        version: version.number,
        version_id: version.public_id,
        open: place == 0 or place == first_other,
        kind: :output
      }
    end)
  end

  # beside_proposal/1 is the versions of `recorded` that Explore's tab frames under its
  # proposal: all but the proposal `main`, which the tab draws itself
  # (`ApiaryWeb.WorkItemComponents.explore_tab/1`). A person's change that the approval
  # records is among them, also of a type that Explore does not declare.
  @spec beside_proposal([map]) :: [map]
  def beside_proposal(recorded),
    do: Enum.reject(recorded, &({&1.type, &1.name} == {"proposal", "main"}))

  # verify?/1 is whether `stage` has an output of the type `verification`: its tab has the
  # frames of `verify_frames/2`, every other stage's tab those of `frames/1`.
  @spec verify?(map) :: boolean
  def verify?(stage), do: "verification" in stage.outputs

  # newest/3 is `newest`, the newest version of each type's `main` (`verify_frames/2`), with
  # each type of the tab's `artifacts` that has no `main` there: the highest number among
  # the newest version of each of its names that a run of the take in `take_in` wrote
  # (`Apiary.Artifacts.of_take_in/2`) and that counts (`Apiary.Artifacts.newest_counted/1`).
  @spec newest(%{String.t() => pos_integer}, [map], integer | nil) ::
          %{String.t() => pos_integer}
  def newest(newest, artifacts, take_in) do
    for artifact <- Artifacts.of_take_in(artifacts, take_in),
        not Map.has_key?(newest, artifact.type),
        %{number: number} = version <- [Artifacts.newest_counted(artifact)],
        not Map.get(version, :withdrawn, false),
        reduce: newest do
      acc -> Map.update(acc, artifact.type, number, &max(&1, number))
    end
  end

  # verify_frames/2 is the output frames of the tab of `stage`, a stage with a
  # `verification` output (`verify?/1`), in its order, with the newest version a run of the
  # take in pushed at the stage of each type (`newest`): `%{type:, name:, version:, open:,
  # kind:}`, `name` `main`, every frame open. A type with no such
  # version has no frame, nor do the review comments, nor the films and pictures
  # (`ApiaryWeb.WorkItemLive.VerifyTab.media/0`), which the verification's frame shows.
  # Each output other than the verification is a frame of the kind `:row`, with its version
  # and its artifact rows, and no text; the verification's frame is of the kind `:output`.
  @spec verify_frames(map, %{String.t() => pos_integer}) :: [map]
  def verify_frames(stage, newest) do
    for type <- stage.outputs,
        Map.has_key?(newest, type),
        type not in ["review-comments" | VerifyTab.media()] do
      %{
        type: type,
        name: "main",
        version: newest[type],
        open: true,
        kind: if(type == "verification", do: :output, else: :row)
      }
    end
  end

  # for_people_first/2 is `frames`, output frames or input frames, with those of the types
  # in `agents` after the others, folded and with `agents: true`. Where the first of
  # `frames` was open, the first of the others is open.
  defp for_people_first(frames, agents) do
    {theirs, people} = Enum.split_with(frames, &MapSet.member?(agents, &1.type))

    people =
      case {frames, people} do
        {[%{open: true} | _], [first | rest]} -> [%{first | open: true} | rest]
        _none -> people
      end

    people ++ Enum.map(theirs, &Map.merge(&1, %{open: false, agents: true}))
  end

  @doc """
  with_inputs/3 is `outputs`, the output frames (`frames/1` or `verify_frames/2`), then
  `inputs`, the input frames (`input_frames/5`), folded, but for an input of a type that an
  output frame already shows: a verification's shows the films and the pictures
  (`ApiaryWeb.WorkItemLive.VerifyTab.media/0`). With no output frame, it is `inputs` as they
  are.

  The frames of the types in `agents` (`Apiary.Processes.agent_types/1`) come after the
  other outputs, and after the other inputs, folded and with `agents: true`: the tab draws
  them in its section Agents' working documents. Where the first output was open, the
  first output for people is open; an input is not opened for an output in the section.
  With no output frame, the first input for people is open where the first input was.
  """
  @spec with_inputs([map], [map], MapSet.t(String.t())) :: [map]
  def with_inputs(outputs, inputs, agents \\ MapSet.new()) do
    shown_with(for_people_first(outputs, agents), for_people_first(inputs, agents))
  end

  defp shown_with([], inputs), do: inputs

  defp shown_with(outputs, inputs) do
    types = Enum.map(outputs, & &1.type)
    shown = if "verification" in types, do: types ++ VerifyTab.media(), else: types
    outputs ++ for(input <- inputs, input.type not in shown, do: %{input | open: false})
  end

  @doc """
  input_frames/5 is, for the current stage's tab where the stage started no run
  (`StageComponents.started_no_run?/1`), the frames of the newest versions of the stage's
  inputs: the person at the gate reads what earlier stages made. `[]` for any other tab.
  Each is `%{type:, name:, version:, version_id:, open:, source:, kind:, input:}`, the
  first `open`, as `frames/1` opens the first of the outputs; `kind` is `:output` and
  `input` true.

  The version that a run made has `source`, `%{stage:, attempt:, run:}`: the name of the
  stage whose run made it, the run's attempt and its number in the workspace (nil for a run
  that is not registered), for the frame's caption. A version with no run, or one whose
  stage the process version no longer has, has `source` nil. Where another input remains,
  the version of the submission type, the `submit.type` of the process version's harness
  template (`submit_type/1`), has no frame in this tab; it stays in the stage's artifacts.
  Where it is the only input, it has the frame, open, so the tab is never empty.
  `artifacts` are the work item's artifacts, as `Apiary.Artifacts.list/1` reads them, and
  `record` is the harness record of the version the work item is in
  (`Apiary.Processes.harness_template/1`), nil for none. `recorded` are the versions that
  other processes' runs made and an approval of the stage records
  (`Apiary.Stages.gate_delivered/3`): an input has the newest of those of its type, of any
  target, in place of the version it names.
  """
  @spec input_frames(map, map, [map], map | nil, [map]) :: [map]
  def input_frames(flow, stage, artifacts, record, recorded \\ []) do
    if stage.id == flow.stage.id and StageComponents.started_no_run?(flow) do
      submit = submit_type(record)
      names = Map.new(flow.stages, &{&1.id, &1.name})

      read = Enum.filter(flow.inputs, &(is_integer(&1.version) and &1.type != "review-comments"))

      shown =
        case Enum.reject(read, &(&1.type == submit)) do
          [] -> read
          others -> others
        end

      shown
      |> Enum.with_index()
      |> Enum.map(fn {input, place} ->
        made = recorded_version(artifacts, input, recorded) || made(artifacts, input)

        %{
          type: input.type,
          name: "main",
          version: if(made, do: made.number, else: input.version),
          version_id: if(made, do: made.public_id, else: input.version_id),
          open: place == 0,
          source: source(made, names),
          kind: :output,
          input: true
        }
      end)
    else
      []
    end
  end

  # The type in `submit.type` of the harness record `record`, nil for none.
  defp submit_type(record) do
    case record do
      %{"submit" => %{"type" => type}} when is_binary(type) -> type
      _none -> nil
    end
  end

  # The version of `input` among `artifacts`, by its public id, of any name of its type, as
  # numbers count per name; nil where none has it.
  defp made(artifacts, %{type: type, version_id: id}) when is_binary(id) do
    artifacts
    |> Enum.filter(&(&1.type == type))
    |> Enum.flat_map(& &1.versions)
    |> Enum.find(&(&1.public_id == id))
  end

  defp made(_artifacts, _input), do: nil

  # The version of `input`'s type among `recorded` that was made last; nil for none.
  defp recorded_version(artifacts, %{type: type}, recorded) do
    ids = for a <- artifacts, a.type == type, v <- a.versions, do: v.public_id

    recorded
    |> Enum.filter(&(&1.public_id in ids))
    |> Enum.max_by(& &1.inserted_at, DateTime, fn -> nil end)
  end

  # Where `version` came from: the stage, attempt and run number of the run that made it,
  # nil for a version with no run or a stage the process version no longer has.
  defp source(version, names) do
    with %{writer: :run, run: %{attempt: attempt} = run} <- version,
         stage when is_binary(stage) <- names[run.stage_id || version.stage_id] do
      %{stage: stage, attempt: attempt, run: run.run && run.run.number}
    else
      _none -> nil
    end
  end

  # approved/3 is `frames` of `stage`, each with the approval it shows (`approval`), nil for
  # none, from `index`, the approval marks (`flow.index`). Only the first frame shows an
  # approval: the newest approval of its version, where the gate of `stage`
  # recorded it as a gate `none` (`gate_none`), with no member (`automatic`) or with the
  # member who accepted the escalation that ended the stage (`by`). The gate is read from
  # the approval, not from the stage today: a later process version may change it. A
  # person gate's approval shows none, a member's or an automatic one.
  @spec approved([map], map, [map]) :: [map]
  def approved(frames, stage, index) do
    frames
    |> Enum.with_index()
    |> Enum.map(fn {frame, place} ->
      Map.put(frame, :approval, if(place == 0, do: approval(frame, stage, index)))
    end)
  end

  defp approval(%{type: type, version: version} = frame, stage, index) do
    name = Map.get(frame, :name, "main")

    with %{approved: ^version, approval: %{stage_id: id} = approval} when id == stage.id <-
           Enum.find(index, &(&1.type == type and &1.name == name)),
         true <- approval.gate_none do
      approval
    else
      _none -> nil
    end
  end
end

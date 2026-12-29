defmodule ApiaryWeb.WorkItemLive.Executions do
  # The work item's Executions tab: the stages canvas of Workspace settings › Workflows
  # (`ApiaryWeb.StagesLive.Canvas`), in view mode, for the version the work item is in,
  # drawn for this work item alone.
  #
  #   * A work item in the take-in process alone has its stages. A work item that was in
  #     other processes of a `qory.process/v2` file (`Apiary.WorkItems.WorkItemProcess`,
  #     its rows live or ended) has a lane for each, numbered and named as on Workspace
  #     settings › Workflows, the take-in process's first and the others in the order of
  #     the file. Each lane has its stages, with their workflows' states as below, read from
  #     the work item's place in that process. A process's start, a run or a session for
  #     that process (`list_entry_id`), counts for the first entry of its first stage that
  #     runs its workflow; one for no process counts for nothing.
  #   * Each card has only the work item's track: the steps of its lane, with no heading,
  #     no line of the tracks that skip the stage and no line of the tracks its gate offers.
  #     A stage the track skips has no card. A work item on no track yet keeps every lane.
  #   * Each workflow entry has its state in the take in, by its place in the stage's
  #     sequence: Done (it passed, or it ended normally with no verdict), Running, Queued,
  #     Paused (its run stopped on a fault in Qory), Waits for a person (its verdict
  #     escalated and the stage waits on it), Did not pass (its verdict, or it stopped or
  #     failed), or Not started (no run). The state is read from the runs and their
  #     sessions of the newest pass; every workflow of a stage after the work item's reads
  #     Not started, also after a move back. A run that ended before it started
  #     (undone, superseded, released or closed) counts for nothing. A loop shows the
  #     round of its newest run beside its limit ("Round 2 of 3"), and its workflows show
  #     that round. A run keeps the place it ran at; one from before runs kept one, or
  #     under another process version, takes the first entry of its workflow.
  #   * A stage shows its newest pass (`newest_pass/1`): Request changes, feedback or
  #     another round start the stage again, and from where the new pass starts, a
  #     workflow reads Not started until the new pass reaches it. The runs of the
  #     earlier passes stay in its list.
  #   * The current stage has "Now", and the workflow that runs or waits for a machine is
  #     marked. A work item that ended, finished or closed, has no "Now": its last stage
  #     keeps its states. A later stage with no workflow has "Not started" beside its
  #     name. In a stage the work item has left, a workflow with no run is hidden. From
  #     the current stage on, an entry whose condition is not met today
  #     (`Apiary.Stages.held_entries/3`) is hidden until it is; in the current stage, an
  #     entry the runner passed over in the newest pass, such as after a first attempt
  #     that passed, is hidden while it has no run in it.
  #   * A stage that the take in passed over to start at a later one
  #     (`Apiary.Stages.start_at/4`) reads Skipped, with no workflows. The stage it
  #     started at has a line of why under its name, where the run that picked it gave
  #     one.
  #   * A work item in no stage at the start of its take in (`Workflow.start/2`) has every
  #     stage Not started.
  #   * Every run of a stage's entry stays in the stage, also one of an entry with
  #     `when: {feedback: new}`.
  #   * A workflow that ran, in any take in, opens the list of its runs, each a link to
  #     its place on the run page.
  @moduledoc false

  use ApiaryWeb, :html

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Organisations, Processes, Repo, Stages}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.{Preparation, Record, Run, Waiting}
  alias Apiary.Stages.Runner
  alias Apiary.WorkItems.{State, WorkItem, WorkItemProcess}
  alias ApiaryWeb.{People, PreparationComponents, RunPaths}
  alias ApiaryWeb.StagesLive.{Canvas, Words}

  # The ends of a run that ended before it started and counts for nothing.
  @unstarted_ends [:closed, :undone, :released, :superseded]

  attr :flow, :map, required: true, doc: "the work item's stage card (`Workflow.page/2`)"
  attr :view, :map, required: true, doc: "`view/4`"

  def executions_tab(assigns) do
    ~H"""
    <section id="work-item-executions" aria-label={gettext("Executions")}>
      <Canvas.canvas
        id="work-item-executions-canvas"
        document={@flow.document}
        mode={:view}
        selectable={false}
        view={@view}
      />
    </section>
    """
  end

  @doc false
  # view/4 is what the canvas draws for the work item `row` of `flow`: the canvas's view of
  # the version the work item is in (`Canvas.view/3`), each stage cut to the work item's
  # track with `run` (its place: "before", "now" or "later", and its word, nil for none)
  # and `states` (each workflow entry by its place, `key/2`: `state`, `word`, `current`
  # and `runs`), each step with its `key` (a loop's `keys`), and each loop with `round`.
  # The stages are those of the take-in process; for a work item that was in other
  # processes (`sections/2`), `processes` has a lane for each, read only, the take-in
  # process's framing the stages and each other's with its own `stages`. The runs are
  # `flow.all_runs`, as `Workflow.page/2` read them, and `people` the names of the gates'
  # members (`people/2`), read here for nil. Each workflow shows its name,
  # `flow.workflow_names` (`Stages.workflow_names/1`), else its id.
  @spec view(Apiary.Accounts.Scope.t(), struct, map, map | nil) :: map
  def view(scope, row, flow, people \\ nil) do
    document = flow.document || %{}
    listed = row |> list_runs() |> Enum.filter(&started?/1)
    sections = sections(row, document, listed)
    by_id = Map.new(for section <- sections, stage <- section.stages, do: {stage["id"], stage})

    # The first stage of each other process, where its start counts.
    firsts =
      for %{process: %{"id" => id}, row: %{}, stages: [first | _rest]} <- sections,
          into: %{},
          do: {id, first}

    runs =
      flow |> Map.get_lazy(:all_runs, fn -> Stages.runs(row) end) |> Enum.filter(&started?/1)

    take_in = take_in(row, runs)
    version = Map.get(flow, :version_id)

    ran =
      for execution <- ran(scope, with_list_runs(runs, listed)),
          execution = placed(execution, by_id, firsts, version),
          execution != nil,
          do: execution

    ctx = %{
      row: row,
      flow: flow,
      document: document,
      names: Map.get(flow, :workflow_names, %{}),
      people: people || people(scope, document),
      ran: ran,
      shown: Enum.filter(ran, &(&1.take_in == take_in)),
      passed_over: passed_over(Map.get(flow, :skips, []), by_id),
      started_later: started_later(Map.get(flow, :stage_skips, []))
    }

    case Enum.map(sections, &{&1, section(ctx, &1)}) do
      [{_taken_in, view}] ->
        view

      [{taken_in, view} | others] ->
        lanes =
          [lane(taken_in, %{}) | for({section, other} <- others, do: lane(section, other))]

        Map.merge(view, %{process_mode: :read, processes: lanes})
    end
  end

  # The processes the work item was in, each `%{process:, number:, row:, stages:}`: the
  # take-in process (`Processes.take_in_process/1`), with no `row`, as the work item
  # carries its place; then each other process with a row of the work item
  # (`Apiary.WorkItems.WorkItemProcess`), its live row, else its newest, or with a start
  # run of it (`Apiary.Stages.start_run/3`, of `listed`), at its first stage, ended once
  # the run ended (`places/2`). Those of the file come in its order, then those the file
  # no longer has, as the version of their start run had them, in the order the work
  # item entered them. `number` is the process's place in the file, from 1, and after its
  # last for one the file no longer has; `stages` are its stages, keyed (`keyed/1`).
  defp sections(row, document, listed) do
    processes = Processes.processes(document)
    taken_in = Processes.take_in_process(document) || %{}
    places = places(row, listed)
    numbered = Enum.with_index(processes, 1)

    others =
      for {process, number} <- numbered,
          process != taken_in,
          place = places[process["id"]],
          place != nil,
          do: process_section(process, number, place)

    in_file = MapSet.new(processes, & &1["id"])

    left =
      places
      |> Enum.reject(fn {id, _place} -> MapSet.member?(in_file, id) end)
      |> left_processes()
      |> Enum.with_index(length(processes) + 1)
      |> Enum.map(fn {{process, place}, number} -> process_section(process, number, place) end)

    number = Enum.find_value(numbered, fn {process, n} -> process == taken_in && n end)
    [process_section(taken_in, number, nil) | others ++ left]
  end

  defp process_section(process, number, place) do
    stages = Enum.map(process["stages"] || [], &keyed/1)

    place =
      case {place, stages} do
        {%{stage_id: nil}, [first | _rest]} -> %{place | stage_id: first["id"]}
        _other -> place
      end

    %{process: process, number: number, row: place, stages: stages}
  end

  # The work item's places by process id, each `%{stage_id:, ended_at:, run_id:}`: of its
  # rows, the live one, else the one that ended last, with the run that started it; of a
  # process with no row, its newest start run of `listed`, with no stage, which is its
  # first (`process_section/3`).
  defp places(%WorkItem{id: id}, listed) do
    rows =
      Repo.all(from p in WorkItemProcess, where: p.work_item_id == ^id)
      |> Enum.group_by(& &1.process_id)
      |> Map.new(fn {process_id, rows} ->
        row =
          Enum.find(rows, &is_nil(&1.ended_at)) || Enum.max_by(rows, & &1.ended_at, DateTime)

        {process_id, %{stage_id: row.stage_id, ended_at: row.ended_at, run_id: row.start_run_id}}
      end)

    starts = for %{stage_id: nil} = run <- listed, do: run

    processes =
      if starts == [],
        do: %{},
        else:
          Repo.all(
            from d in DispatchRun,
              where: d.id in ^Enum.map(starts, & &1.dispatch_run_id),
              select: {d.id, d.list_entry_id}
          )
          |> Map.new()

    starts
    |> Enum.reverse()
    |> Map.new(
      &{processes[&1.dispatch_run_id],
       %{stage_id: nil, ended_at: &1.ended_at, run_id: &1.dispatch_run_id}}
    )
    |> Map.merge(rows)
  end

  defp places(_row, _listed), do: %{}

  # The processes of `places` that the file no longer has, each `{process, place}`, as the
  # version of the run that started each had it, in the order those runs were queued; one
  # whose run or version has no such process is left out.
  defp left_processes([]), do: []

  defp left_processes(places) do
    runs =
      Repo.all(
        from d in DispatchRun,
          where: d.id in ^for({_id, %{run_id: id}} <- places, is_binary(id), do: id),
          select: {d.id, {d.process_version_id, d.inserted_at}}
      )
      |> Map.new()

    versions =
      Repo.all(
        from v in Processes.Version,
          where: v.id in ^for({_id, {version, _at}} <- runs, is_binary(version), do: version)
      )
      |> Map.new(&{&1.id, &1})

    left =
      for {id, place} <- places,
          {version_id, at} <- [runs[place.run_id]],
          process = Enum.find(Processes.processes(versions[version_id]), &(&1["id"] == id)),
          process != nil,
          do: {at, {process, place}}

    left |> Enum.sort_by(&elem(&1, 0), DateTime) |> Enum.map(&elem(&1, 1))
  end

  # A process's lane: its id, its number and name, and for a process other than the take-in
  # one, its cards (`view`'s `stages`).
  defp lane(section, view) do
    %{
      id: section.process["id"],
      number: section.number,
      name: section.process["name"],
      starts: [],
      steps: [],
      column: true,
      selected: false
    }
    |> Map.merge(Map.take(view, [:stages]))
  end

  # The view of the stages of one process: the work item's place there is the one it
  # carries for the take-in process (`flow.stage`), else its row's; a row that ended, as
  # a work item that ended, has no "Now".
  defp section(ctx, %{stages: stages} = section) do
    %{flow: flow, row: row, names: names, people: people} = ctx
    document = ctx.document |> Map.delete("processes") |> Map.put("stages", stages)
    stage_ids = MapSet.new(stages, & &1["id"])

    {stage_id, ended?} =
      case section.row do
        nil -> {flow.stage.id, Map.get(row, :state) in State.ended_states()}
        place -> {place.stage_id, not is_nil(place.ended_at)}
      end

    here = &MapSet.member?(stage_ids, &1.stage_id)
    shown = Enum.filter(ctx.shown, here)
    at = Enum.find_index(stages, &(&1["id"] == stage_id))
    current = unless ended?, do: current(shown)
    held = if ended?, do: %{}, else: held(row, stages, at, Map.get(flow, :held_read, %{}))

    # Without "processes", the canvas draws these keyed stages as the one lane.
    base = Canvas.view(document, :view, selectable: false, people: people, names: names)

    cards =
      for {{stage, card}, i} <- Enum.with_index(Enum.zip(stages, base.stages)),
          lanes = lanes(stage, card, document, flow.track, names),
          lanes != nil do
        place = place(i, at, ended?)
        here? = &(&1.stage_id == stage["id"])
        stage_ran = Enum.filter(shown, here?)
        every = Enum.filter(ctx.ran, here?)
        pass = newest_pass(stage_ran, stage["shared_run"] == true)
        pass_skips = pass_skips(ctx.passed_over[stage["id"]], pass, ctx.shown)
        by_key = if place == :later, do: %{}, else: by_key(pass, pass_skips, stage_ran)
        lanes = Enum.map(lanes, &with_rounds(&1, stage, by_key))

        states =
          if place == :before and stage_ran == [],
            do: %{},
            else: states(lanes, place, by_key, every, current)

        {over, over_held} = over(pass_skips)

        hold = %{
          held: held[stage["id"]] || MapSet.new(),
          over: over,
          over_held: over_held,
          ran: MapSet.new(pass, & &1.key)
        }

        shown_lanes = hidden(lanes, states, place, stage_ran, hold)

        skipped? =
          place == :before and stage_ran == [] and
            MapSet.member?(ctx.started_later, stage["id"])

        shown_lanes = if skipped?, do: [], else: shown_lanes

        run =
          if is_nil(stage_id),
            do: %{place: "later", word: gettext("Not started")},
            else: place |> stage_run(shown_lanes) |> started(stage["id"], skipped?, flow[:start])

        card
        |> Map.merge(%{lanes: shown_lanes, states: states, run: run})
        |> on_track(stage, document, flow.track, people)
      end

    %{base | stages: cards}
  end

  ## The places of the entries

  # The stage with each workflow entry's place as its "key" (`key/2`), which the canvas's
  # steps keep (`Words.card_lane/3`).
  defp keyed(stage) do
    sequence =
      for {entry, i} <- Enum.with_index(stage["sequence"] || []) do
        case entry do
          %{"loop" => %{"body" => body} = loop} ->
            body = for {item, j} <- Enum.with_index(body), do: Map.put(item, "key", key(i, j))
            %{entry | "loop" => %{loop | "body" => body}}

          %{} ->
            Map.put(entry, "key", key(i, nil))

          other ->
            other
        end
      end

    Map.put(stage, "sequence", sequence)
  end

  # The place of the entry `i` of a stage's sequence, `j` of a loop's body: "2", "3.1".
  defp key(i, nil), do: Integer.to_string(i)
  defp key(i, j), do: "#{i}.#{j}"

  # The runs with `listed`, the work item's start runs and runs of other processes
  # (`list_runs/1`), each with `list` true. Newest first: in a take in, its start run is
  # before its stages' runs, and a run at a stage is in the order of its attempt.
  defp with_list_runs(runs, listed) do
    case listed do
      [] ->
        runs

      listed ->
        Enum.sort_by(
          runs ++ Enum.map(listed, &Map.put(&1, :list, true)),
          &{&1.take_in, if(&1.stage_id, do: 1, else: 0), &1.attempt || 0},
          :desc
        )
    end
  end

  # Its start runs, of a work item taken in from a change request
  # (`Apiary.Stages.start_runs/1`), and its runs at a stage (`Apiary.Stages.list_runs/1`).
  defp list_runs(%Apiary.WorkItems.WorkItem{} = row),
    do: Stages.start_runs(row) ++ Stages.list_runs(row)

  defp list_runs(_row), do: []

  # The workflow of a process's stages that runs or waits for a machine: the newest.
  defp current(shown), do: Enum.find(Enum.reverse(shown), &(&1.state in [:running, :queued]))

  # The execution with its place (`key`) in its stage of `by_id`: the place its run or
  # session kept, where it ran under the version the work item is in (`version`); else,
  # for a run from before runs kept one or under another process version, the first entry
  # of its workflow; nil for none. A run of another process (`list`) is the start of
  # the process it names (`process`): it counts at its first stage of `firsts`, in its
  # first round, at the first entry that runs its workflow. One of no such process is
  # dropped (nil).
  defp placed(%{list: true} = execution, _by_id, firsts, _version) do
    with %{} = stage <- firsts[execution.process] do
      {key, step} =
        case named(stage, execution.workflow) do
          {i, j} -> {key(i, j), {i, 1, j || -1}}
          nil -> {nil, execution.step}
        end

      Map.merge(execution, %{stage_id: stage["id"], key: key, round: 1, step: step})
    end
  end

  defp placed(execution, by_id, _firsts, version) do
    case by_id[execution.stage_id] do
      nil ->
        Map.put(execution, :key, nil)

      stage ->
        place =
          if is_integer(execution.stage_entry) and same_version?(execution, version),
            do: {execution.stage_entry, execution.loop_entry},
            else: named(stage, execution.workflow)

        Map.put(execution, :key, place && key(elem(place, 0), elem(place, 1)))
    end
  end

  defp same_version?(%{process_version_id: id}, version)
       when is_binary(id) and is_binary(version),
       do: id == version

  defp same_version?(_execution, _version), do: true

  # The place of the first entry of `stage` that runs `workflow`; nil for none.
  defp named(stage, workflow) do
    Enum.find_value(Enum.with_index(stage["sequence"] || []), fn {entry, i} ->
      List.first(named_at(entry, i, workflow))
    end)
  end

  defp named_at(%{"loop" => %{"body" => body}}, i, workflow),
    do: for({item, j} <- Enum.with_index(body), item["workflow"] == workflow, do: {i, j})

  defp named_at(%{"workflow" => workflow}, i, workflow), do: [{i, nil}]
  defp named_at(_entry, _i, _workflow), do: []

  ## The stages

  # The lanes of the card of `stage` for the work item's track: the one lane of that track,
  # with no heading; every lane for a work item on no track; nil where the track skips the
  # stage.
  defp lanes(_stage, card, _document, nil, _names), do: card.lanes

  defp lanes(stage, _card, document, %{id: track}, names) do
    case Words.card_lane(stage, document, track, names) do
      nil -> nil
      lane -> [lane]
    end
  end

  # The card's label, of the lanes it shows. A card cut to the work item's track has no
  # line of the tracks that skip it and none of the tracks its gate offers.
  defp on_track(card, stage, document, nil, people),
    do: %{card | label: Words.card_label(stage, people, document, card.lanes)}

  defp on_track(card, stage, _document, _track, people) do
    card
    |> Map.drop([:condition, :offers])
    |> Map.put(:label, Words.card_label(stage, people, nil, card.lanes))
  end

  @doc false
  # people/2 is the names a gate line gives its approvers in `document`: the workspace's
  # members, where a gate lists some, as Workspace settings › Workflows reads them; %{}
  # where none does. The page reads them once for the members the gates list
  # (`people_key/1`) and passes them to `view/4`.
  @spec people(Apiary.Accounts.Scope.t(), map) :: map
  def people(scope, document) do
    if people_key(document) != [] do
      scope
      |> Organisations.list_workspace_members()
      |> Map.new(&{&1.user.id, People.short(People.email(&1.user))})
    else
      %{}
    end
  end

  @doc false
  # people_key/1 is the members the gates of `document` list, sorted: the names of
  # `people/2` are read again only when it changes.
  @spec people_key(map | nil) :: [term]
  def people_key(document) do
    for(
      %{"gate" => %{"approvers" => %{"members" => [_ | _] = members}}} <-
        Processes.stages(document),
      member <- members,
      do: member
    )
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The stage's place: before, at or after the work item's stage (`at`). The stage of a
  # work item that ended, finished or closed, is its last (`:last`), not "Now".
  defp place(_i, nil, _ended?), do: :later
  defp place(i, at, _ended?) when i < at, do: :before
  defp place(i, at, true) when i == at, do: :last
  defp place(i, at, false) when i == at, do: :now
  defp place(_i, _at, _ended?), do: :later

  # The word beside the stage's name: "Now" for the current stage; "Not started" for a
  # later stage with no workflow on the track, as no workflow carries it. The last stage of
  # a work item that ended has none.
  defp stage_run(:now, _lanes), do: %{place: "now", word: gettext("Now")}
  defp stage_run(:last, _lanes), do: %{place: "before", word: nil}

  defp stage_run(:later, lanes) do
    if Enum.all?(lanes, &(&1.sequence == [])),
      do: %{place: "later", word: gettext("Not started")},
      else: %{place: "later", word: nil}
  end

  defp stage_run(:before, _lanes), do: %{place: "before", word: nil}

  # The stages the take in passed over whole to start at a later one
  # (`Apiary.Stages.start_at/4`).
  defp started_later(stage_skips),
    do: for(%{reason: "started_later", stage_id: id} <- stage_skips, into: MapSet.new(), do: id)

  # Such a stage reads Skipped, with no workflows, while no run of the take in ran in it.
  # The stage the take in started at has a line of why under its name, where the run that
  # picked it gave one.
  defp started(_run, _id, true, _start), do: %{place: "before", word: gettext("Skipped")}

  # An agent wrote why: the canvas draws plain text, so its words without marks.
  defp started(run, id, false, %{stage_id: id, reason: why}) when is_binary(why) do
    words = why |> ApiaryWeb.ArtifactLive.Markdown.inline() |> ApiaryWeb.RichText.plain_text()
    Map.put(run, :line, gettext("Started here: %{why}", why: words))
  end

  defp started(run, _id, false, _start), do: run

  # The workflow entries the runner passed over in the take in (`Apiary.Stages.skips/1`),
  # by stage id, each `%{key:, attempt:, condition:}`: its place, the newest attempt of the
  # take in when it was passed over, and whether a condition held it back (else, such as
  # after a first attempt that passed, it is passed over for the rest of the pass).
  defp passed_over(skips, by_id) do
    for skip <- skips,
        stage = by_id[skip.stage_id],
        stage != nil,
        place = skip_place(skip, stage),
        place != nil,
        reduce: %{} do
      acc ->
        item = %{
          key: key(elem(place, 0), elem(place, 1)),
          attempt: skip.after_attempt,
          condition: skip.reason in [nil, "feedback"]
        }

        Map.update(acc, skip.stage_id, [item], &[item | &1])
    end
  end

  defp skip_place(%{stage_entry: i} = skip, _stage) when is_integer(i), do: {i, skip.loop_entry}
  defp skip_place(skip, stage), do: named(stage, skip.workflow)

  # The entries of `passed` that the runner passed over in the stage's newest pass
  # (`pass`, oldest first). Each record has the newest attempt of the take in when the
  # runner passed the entry over (`Apiary.Stages.Skip`); attempts only grow
  # (`Apiary.Dispatches`). A record is in the pass when that attempt is at or after the
  # attempt of the pass's first run. Feedback and Request changes start the stage again at
  # its first entry, and the runner passes over the entries before the first one it runs
  # before it queues that run: those records have an attempt from the newest run of
  # `shown` (the runs of the take in) before the pass, and places before the pass's first
  # run, one of them in the stage's first entry. An older run of a shared run writes such
  # records too, as it passes entries over between its sessions, but never in the first
  # entry, which comes before its first session: so these records are in the pass only
  # when one of them is in the first entry. No time is compared: a run's end can be
  # recorded after the next pass started. With no run in the pass, every record.
  defp pass_skips(nil, _pass, _shown), do: []

  defp pass_skips(passed, pass, shown) do
    case pass
         |> Enum.map(& &1.attempt)
         |> Enum.filter(&is_integer/1)
         |> Enum.min(fn -> nil end) do
      nil ->
        passed

      first ->
        start = order(hd(pass).key)

        before =
          for(%{attempt: attempt} <- shown, is_integer(attempt), attempt < first, do: attempt)
          |> Enum.max(fn -> 0 end)

        {in_pass, other} =
          Enum.split_with(passed, &(not is_integer(&1.attempt) or &1.attempt >= first))

        at_start =
          Enum.filter(other, &(&1.attempt >= before and order(&1.key) < start))

        if Enum.any?(at_start, &(elem(order(&1.key), 0) == 0)),
          do: in_pass ++ at_start,
          else: in_pass
    end
  end

  # The places of the entries the runner passed over in the newest pass (`pass_skips/3`):
  # `{over, over_held}`, those passed over for another reason than a condition, such as
  # after a first attempt that passed, and those a condition held back.
  defp over(skips) do
    {held, other} = Enum.split_with(skips, & &1.condition)
    {MapSet.new(other, & &1.key), MapSet.new(held, & &1.key)}
  end

  # The entries whose condition is not met today, from the current stage on: by stage id,
  # a `MapSet` of their places (`key/2`).
  defp held(_row, _stages, nil, _read), do: %{}

  defp held(row, stages, at, read) do
    row
    |> Stages.held_entries(stages |> Enum.drop(at) |> Enum.map(& &1["id"]), read)
    |> Enum.group_by(fn {id, _i, _j} -> id end, fn {_id, i, j} -> key(i, j) end)
    |> Map.new(fn {id, keys} -> {id, MapSet.new(keys)} end)
  end

  # The stage's runs of the take in (`stage_ran`) by place: those of the newest pass for a
  # place at or after where that pass started, and those of every pass for a place before
  # it, which the new pass does not run again. The pass starts at the earliest of its
  # first run's place and the places the runner passed over in it (`pass_skips`): feedback
  # and Request changes start it at the first entry, also where the runner passes that
  # entry over. Each place's runs are oldest first. A stage after the work item's has
  # none: its workflows are not reached yet.
  defp by_key(pass, pass_skips, stage_ran) do
    start = if pass != [], do: [hd(pass) | pass_skips] |> Enum.map(&order(&1.key)) |> Enum.min()

    in_pass = MapSet.new(pass, & &1.n)

    stage_ran
    |> Enum.filter(&(&1.n in in_pass or (start != nil and order(&1.key) < start)))
    |> Enum.group_by(& &1.key)
  end

  # The newest pass of a stage's runs (oldest first): the newest run, for a stage that runs
  # its workflows as one run's sessions (`shared?`, or its newest run has sessions), also
  # while that run has no session yet; else the runs from the last one whose place and
  # round (`step`: entry, round, loop entry) do not come after those of the run before
  # it, where Request changes, feedback or another round started the stage again.
  defp newest_pass([], _shared?), do: []

  defp newest_pass(stage_ran, shared?) do
    case List.last(stage_ran) do
      %{run: run} = newest when shared? or newest.shared ->
        Enum.filter(stage_ran, &(&1.run == run))

      _separate ->
        stage_ran
        |> Enum.chunk_while([], &pass_step/2, &{:cont, Enum.reverse(&1), []})
        |> List.last()
    end
  end

  defp pass_step(execution, [previous | _rest] = chunk) when previous.step >= execution.step,
    do: {:cont, Enum.reverse(chunk), [execution]}

  defp pass_step(execution, chunk), do: {:cont, [execution | chunk]}

  # A place's order in the sequence: its entry, then its place in a loop's body.
  defp order(nil), do: {-1, -1}

  defp order(key) do
    case key |> String.split(".") |> Enum.map(&String.to_integer/1) do
      [i] -> {i, -1}
      [i, j] -> {i, j}
    end
  end

  # Each loop of `lane` with the round its workflows show: that of the newest run of one
  # of its workflows (`by_key`), with the loop's limit ("Round 2 of 3"); nil where none
  # ran. The limit is the loop's rounds, or the round where a member gave more.
  defp with_rounds(lane, stage, by_key) do
    sequence =
      Enum.map(lane.sequence, fn
        %{loop: _label, keys: keys} = step ->
          case round_of(keys, by_key) do
            nil ->
              Map.put(step, :round, nil)

            round ->
              rounds = max(round, limit(stage, keys))

              step
              |> Map.put(
                :round,
                gettext("Round %{round} of %{rounds}",
                  round: Format.number(round),
                  rounds: Format.number(rounds)
                )
              )
              |> Map.put(:shown_round, round)
          end

        step ->
          step
      end)

    %{lane | sequence: sequence}
  end

  defp round_of(keys, by_key) do
    newest =
      keys
      |> Enum.flat_map(&Map.get(by_key, &1, []))
      |> Enum.filter(&is_integer(&1.round))
      |> Enum.max_by(& &1.n, fn -> nil end)

    newest && newest.round
  end

  # The limit of the loop of `stage` whose body has the places `keys`.
  defp limit(stage, [key | _keys]) do
    {index, _j} = order(key)
    Runner.rounds(stage, index) || 1
  end

  # Each workflow entry of the lanes by its place: its state, its word, whether it is the
  # current workflow, and the list of its runs in every take in (`every`).
  defp states(lanes, place, by_key, every, current) do
    for lane <- lanes, step <- lane.sequence, {key, round} <- keys(step), into: %{} do
      runs =
        by_key
        |> Map.get(key, [])
        |> Enum.filter(&(is_nil(round) or &1.round == round))

      {state, word} = entry_state(List.last(runs))

      {key,
       %{
         state: Atom.to_string(state),
         word: word,
         current: place == :now and current != nil and Enum.any?(runs, &(&1.n == current.n)),
         runs: links(Enum.filter(every, &(&1.key == key)))
       }}
    end
  end

  defp keys(%{keys: keys} = step), do: Enum.map(keys, &{&1, step[:shown_round]})
  defp keys(%{key: key}), do: [{key, nil}]

  # In a stage the work item has left, a workflow with no run in the take in is hidden, and
  # a loop left with none; a stage with no run at all, passed over whole, keeps them with
  # no state. From the current stage on, an entry whose condition is not met today
  # (`hold.held`) is hidden while it reads Not started, and a loop left with none: an
  # entry before where the new pass started keeps its state. In the current stage, an entry
  # the runner passed over in the newest pass and that has no run in it (`hold.ran`) is
  # hidden too: one passed over for another reason than a condition, such as after a first
  # attempt that passed (`hold.over`), and one a condition held back while that condition
  # is still not met (`hold.over_held`). In the last stage of a work item that ended, every
  # entry the runner passed over in the newest pass is hidden.
  defp hidden(lanes, states, :before, stage_ran, _hold) when stage_ran != [],
    do: keep(lanes, &(states[&1].state != "not_reached"))

  defp hidden(lanes, _states, :before, _stage_ran, _hold), do: keep(lanes, fn _key -> true end)

  defp hidden(lanes, states, :later, _stage_ran, hold),
    do: keep(lanes, &(&1 not in hold.held or states[&1].current))

  defp hidden(lanes, states, place, _stage_ran, hold) do
    keep(lanes, fn key ->
      states[key].current or
        not (held?(key, states, hold) or passed_over?(key, place, hold))
    end)
  end

  defp held?(key, states, hold), do: key in hold.held and states[key].state == "not_reached"

  defp passed_over?(key, place, hold) do
    key not in hold.ran and
      (key in hold.over or
         (key in hold.over_held and (place == :last or key in hold.held)))
  end

  defp keep(lanes, kept?) do
    for lane <- lanes do
      %{lane | sequence: for(step <- lane.sequence, step = kept(step, kept?), do: step)}
    end
  end

  # A loop keeps one return line for each workflow it keeps (`returns`, and
  # `spoken_returns` for the card's label), and neither list where no line is left, as a
  # loop with no return has none (`Words.card_lanes/3`).
  defp kept(%{keys: keys, workflows: names} = step, kept?) do
    places = for {key, at} <- Enum.with_index(keys), kept?.(key), do: at

    case places do
      [] ->
        nil

      places ->
        only = fn list -> Enum.map(places, &Enum.at(list, &1)) end

        step
        |> Map.merge(%{keys: only.(keys), workflows: only.(names)})
        |> Map.merge(Map.new(Map.take(step, [:names]), fn {key, list} -> {key, only.(list)} end))
        |> kept_returns(only)
        |> Map.delete(:shown_round)
    end
  end

  defp kept(%{key: key} = step, kept?), do: if(kept?.(key), do: step)

  defp kept_returns(%{returns: lines} = step, only) do
    if Enum.any?(only.(lines)) do
      Map.merge(
        step,
        Map.new(Map.take(step, [:returns, :spoken_returns]), fn {key, list} ->
          {key, only.(list)}
        end)
      )
    else
      Map.drop(step, [:returns, :spoken_returns])
    end
  end

  defp kept_returns(step, _only), do: step

  ## The runs

  # Whether a run started, or may still: one that ended before it started for an undo, a
  # newer run, a release or a close counts for nothing.
  defp started?(%{status: :ended, started_at: nil, end_cause: cause})
       when cause in @unstarted_ends,
       do: false

  defp started?(_run), do: true

  # The take in the tab shows: the work item's, else that of its newest run.
  defp take_in(%{take_in: take_in}, _runs) when is_integer(take_in), do: take_in
  defp take_in(_row, [run | _runs]), do: run.take_in
  defp take_in(_row, []), do: nil

  # Each time a workflow ran on the work item, in every take in, oldest first, numbered in
  # that order (`n`): each session of a run with sessions
  # (`Apiary.Stages.run_sessions/1`), and a run with none as one, but for a run whose
  # first answer was the end, with its stage, its place, workflow, round, take in, state,
  # and the run's number and the path of its place on the run page, where the reader may
  # read the run. A run of another process (`list`) is one, with `process`, the process it
  # ran (`list_entries/1`). A waiting run that continues a run that paused has its wait on
  # its model keys (`starts`, `Apiary.Runs.Waiting.starts_all/3`), read once for them all.
  defp ran(scope, runs) do
    ids = for %{id: id} when is_binary(id) <- runs, do: id

    waits =
      Waiting.starts_all(
        for(%{status: :waiting, continues: true, dispatch_run_id: id} <- runs, do: id),
        DateTime.utc_now(),
        scope.user
      )

    sessions = Stages.run_sessions(ids)

    registered = registered(ids)
    entries = list_entries(runs)

    ctx = %{
      scope: scope,
      readable: RunPaths.readable(scope, Enum.map(Map.values(registered), & &1.workspace_id))
    }

    paths = Map.new(registered, fn {id, run} -> {id, RunPaths.run_path(ctx, run)} end)

    starts =
      Record.session_starts_of(
        scope,
        for({id, run} <- registered, paths[id] && sessions[id] not in [nil, []], do: run)
      )

    runs
    |> Enum.reverse()
    |> Enum.flat_map(fn run ->
      registered = registered[run.id]
      path = paths[run.id]
      number = registered && registered.number
      rows = Map.get(sessions, run.id, [])

      staged =
        cond do
          Map.get(run, :stage_session) == :none ->
            []

          rows == [] ->
            [
              run
              |> execution(run, ran_state(run), number, path)
              |> Map.merge(%{
                continues: Map.get(run, :continues, false),
                starts: waits[Map.get(run, :dispatch_run_id)],
                process: entries[Map.get(run, :dispatch_run_id)]
              })
            ]

          true ->
            anchors =
              if path,
                do: anchors(scope, registered, rows, starts[registered.id] || [], run),
                else: %{}

            last = List.last(rows)

            for session <- rows do
              path = path && with_anchor(path, anchors[session.sequence])

              run
              |> execution(session, session_state(session, run, session == last), number, path)
              |> Map.put(:shared, true)
            end
        end

      staged
    end)
    |> Enum.with_index()
    |> Enum.map(fn {execution, n} -> Map.put(execution, :n, n) end)
  end

  # The process that each run of `runs` of another process ran, by its run of the queue:
  # in a `qory.process/v2` file, the id of the process it starts.
  defp list_entries(runs) do
    alone = for %{list: true, dispatch_run_id: id} <- runs, do: id

    if alone == [],
      do: %{},
      else:
        Repo.all(from d in DispatchRun, where: d.id in ^alone, select: {d.id, d.list_entry_id})
        |> Map.new()
  end

  # Each registered run of `ids`, by its public id.
  defp registered([]), do: %{}

  defp registered(ids) do
    Repo.all(from r in Run.registered(), where: r.public_id in ^ids)
    |> Map.new(&{&1.public_id, &1})
  end

  # One time a workflow ran: `run`'s, at the place of `at`, the run or its session.
  defp execution(run, at, state, number, path),
    do: %{
      run: run.id,
      shared: false,
      list: Map.get(run, :list, false),
      stage_id: run.stage_id,
      stage_entry: at.stage_entry,
      loop_entry: at.loop_entry,
      workflow: at.workflow,
      round: at.round,
      # Where it ran in its stage's sequence: entry, round, loop entry (`newest_pass/1`).
      step: {at.stage_entry || -1, at.round || 0, at.loop_entry || -1},
      take_in: run.take_in,
      attempt: Map.get(run, :attempt),
      process_version_id: Map.get(run, :process_version_id),
      state: state,
      number: number,
      path: path,
      continues: false,
      starts: nil,
      process: nil
    }

  # The state and word of a workflow entry, of its newest run: Paused with when it starts
  # while that run continues a run that paused and waits on a limit, Queued while it waits
  # for anything else; else that run's state; Not started with no run.
  defp entry_state(nil), do: {:not_reached, word(:not_reached)}

  defp entry_state(%{state: :queued, continues: true, starts: starts}) when starts != nil do
    if limit?(starts),
      do: {:paused, word(:paused) <> " · " <> PreparationComponents.starts_words(starts, nil)},
      else: {:queued, word(:queued)}
  end

  defp entry_state(%{state: state}), do: {state, word(state)}

  defp limit?({:report_wait, %DateTime{}}), do: true

  defp limit?({kind, _provider, %DateTime{}}) when kind in [:cooldown, :cooldown_or_new_key],
    do: true

  defp limit?(_starts), do: false

  defp with_anchor(path, nil), do: path
  defp with_anchor(path, anchor), do: path <> "#" <> anchor

  # The id of each session's Start session on the run page, by the session's sequence: the
  # run page numbers the run's agent sessions in the order they started (its
  # `dev.qory.session.started`, `Apiary.Runs.Preparation`, `ApiaryWeb.PreparationComponents`).
  # A session a report ended has the start of its number; one no report ended yet, the
  # next start that no such session has, after the run's session before it, else the place
  # the run page has for the next session, once the machine prepares it
  # (`PreparationComponents.session_places/1`). Any other session has no place there, and
  # its link goes to the run. The run's preparation is read only for such a next session
  # of a run that has not ended (`dispatch`, its record in `Apiary.Stages.runs/1`); a run
  # that ended has no next session. `starts` are the run's session starts
  # (`Record.session_starts_of/2`).
  defp anchors(scope, run, sessions, starts, dispatch) do
    started = for start <- starts, not start.bare, do: start.session

    numbered = Enum.with_index(started, 1)
    reported = for %{forager_session: number} when is_integer(number) <- sessions, do: number
    free = for {number, _index} = start <- numbered, number not in reported, do: start

    {anchors, _left} =
      Enum.map_reduce(sessions, free, fn session, left ->
        case session.forager_session do
          number when is_integer(number) ->
            index = Enum.find_value(numbered, fn {n, index} -> n == number && index end)
            {{session.sequence, index && session_anchor(index)}, left}

          nil ->
            case after_session(left, session.session_before) do
              [{_number, index} | rest] ->
                {{session.sequence, session_anchor(index)}, rest}

              [] ->
                {{session.sequence, next_anchor(scope, run, dispatch, length(started))}, :none}

              :none ->
                {{session.sequence, nil}, :none}
            end
        end
      end)

    Map.new(anchors)
  end

  # The starts `left`, each `{number, index}`, after the one of the session `before`, nil
  # for none.
  defp after_session(left, before) when is_list(left) and is_integer(before),
    do: Enum.reject(left, fn {number, _index} -> is_integer(number) and number <= before end)

  defp after_session(left, _before), do: left

  # The place of the session after the run's `started` sessions, where the run page has it.
  defp next_anchor(_scope, _run, %{status: :ended}, _started), do: nil

  defp next_anchor(scope, run, _dispatch, started) do
    places = PreparationComponents.session_places(Preparation.read(scope, run))
    if places > started, do: session_anchor(started + 1)
  end

  # The id of the nth Start session on the run page (`PreparationComponents`).
  defp session_anchor(1), do: "prepare-machine-session"
  defp session_anchor(n), do: "prepare-machine-session-#{n}"

  # A run with no session: queued or running while it goes on; paused where it
  # stopped on a fault in Qory; stopped where it paused on its model keys (`exit_state` paused);
  # waits for a person where its verdict escalated and the stage waits on it; once it
  # ended, passed with a verdict it stored, did not pass with one that did not
  # pass or where it stopped or failed, else done: it ended normally with no verdict, such
  # as Explore's run with its proposal (`proposal`).
  defp ran_state(%{status: status}) when status in [:waiting, :claimed], do: :queued
  defp ran_state(%{status: :handed_over}), do: :running
  defp ran_state(%{paused: true}), do: :paused
  defp ran_state(%{exit_state: "paused"}), do: :stopped
  defp ran_state(%{waits: true}), do: :waits
  defp ran_state(%{stopped: true}), do: :failed
  defp ran_state(%{verdict: :failed}), do: :failed
  defp ran_state(%{verdict: :passed, proposal: false}), do: :passed
  defp ran_state(_run), do: :done

  # A session, by the verdict it stored (`own_verdict`), not by how its run ended after
  # it: one no report ended is queued or running while its run is; the last of a run that
  # stopped on a fault in Qory, unless it succeeded, is paused, and of a run that paused on
  # its model keys, stopped; an escalate waits for a person while the stage
  # waits on its run, and else did not pass; else passed or did not pass by its verdict;
  # done where it ended normally with none; did not pass where it failed or was cancelled,
  # or its run ended before a report.
  defp session_state(%{state: nil}, %{status: status}, _last?)
       when status in [:waiting, :claimed],
       do: :queued

  defp session_state(%{state: nil}, %{status: :handed_over}, _last?), do: :running

  defp session_state(%{state: state}, %{paused: true}, true) when state != "succeeded",
    do: :paused

  defp session_state(%{state: state}, %{exit_state: "paused"}, true) when state != "succeeded",
    do: :stopped

  defp session_state(%{own_verdict: :escalate}, %{waits: true}, _last?), do: :waits
  defp session_state(%{own_verdict: :escalate}, _run, _last?), do: :failed
  defp session_state(%{own_verdict: :passed}, _run, _last?), do: :passed
  defp session_state(%{own_verdict: :failed}, _run, _last?), do: :failed
  defp session_state(%{state: "succeeded"}, _run, _last?), do: :done
  defp session_state(_session, _run, _last?), do: :failed

  # The runs of a workflow as its list: "Run 10 · round 1" and the state, each with the
  # path of its place on the run page; a run with no number yet has no entry.
  defp links(ran) do
    for %{number: number} = item when is_integer(number) <- ran do
      state = row_state(item.state)

      %{
        label: run_label(number, item.round),
        path: item.path,
        state: Atom.to_string(state),
        word: word(state)
      }
    end
  end

  # A run's row reads Stopped where it stopped on a fault in Qory, as the run does in
  # every list; the entry it is a run of reads Paused.
  defp row_state(:paused), do: :stopped
  defp row_state(state), do: state

  defp run_label(number, round) when is_integer(round),
    do: gettext("Run %{run} · round %{round}", run: number, round: Format.number(round))

  defp run_label(number, _round), do: gettext("Run %{run}", run: number)

  defp word(:passed), do: gettext("Done")
  defp word(:done), do: gettext("Done")
  defp word(:running), do: gettext("Running")
  defp word(:queued), do: gettext("Queued")
  defp word(:paused), do: gettext("Paused")
  defp word(:stopped), do: gettext("Stopped")
  defp word(:waits), do: gettext("Waits for a person")
  defp word(:failed), do: gettext("Did not pass")
  defp word(:not_reached), do: gettext("Not started")
end

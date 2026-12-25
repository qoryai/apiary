defmodule ApiaryWeb.StagesLive.Words do
  # The words of the Workflows page that more than one place shows: a stage card's lines, the
  # placement check's lines, a version's changes and a refused save. The canvas gets
  # them as text, never as markup.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.RichText, only: [rich_gettext: 2]

  alias Apiary.Processes
  alias Apiary.Stages.{AcceptedGate, Runner}
  alias ApiaryWeb.StagesLive.Draft

  # The stages of the process of `doc` that has the stage `stage_id`, in order; none for
  # a stage no process has.
  defp process_stages(doc, stage_id),
    do: (Processes.process_of(doc, stage_id) || %{})["stages"] || []

  @doc false
  # process_starts/2 is the lines of what starts `process`, a process of a
  # `qory.process/v2` document, in this order: take in, its event (by `labels`, the label
  # of each kind; a kind none labels as itself, with `code`), new feedback, and the … menu.
  # Each is `%{text: words, code: boolean}`.
  def process_starts(process, labels) do
    start = process["start"] || %{}

    [
      start["take_in"] == true && gettext("When taken in"),
      is_binary(start["event"]) && event_words(start["event"], labels),
      start["feedback"] == "new" && gettext("When a member gives feedback"),
      start["member"] == true && gettext("From the … menu")
    ]
    |> Enum.filter(& &1)
    |> Enum.map(fn
      {kind, :code} -> %{text: kind, code: true}
      words -> %{text: words, code: false}
    end)
  end

  defp event_words(kind, labels) do
    case labels do
      %{^kind => label} -> label
      _none -> {kind, :code}
    end
  end

  @doc false
  # The words of the "Starts" choice for new feedback.
  def feedback_start, do: gettext("When a member gives feedback")

  @doc false
  # The words of the "From the … menu" choice.
  def member_start, do: gettext("From the … menu")

  # A stage's gate, with each named approver by name: `people` maps a person's user id,
  # as the document keeps it, to the name the page shows. The id is never shown. `doc` is
  # the stage's document, nil for none, which says whether change requests pass the gate
  # too (`Apiary.Stages.AcceptedGate.at?/2`).
  @doc false
  def gate_line(stage, people, doc \\ nil)
  def gate_line(%{"gate" => %{"kind" => "none"}}, _people, _doc), do: gettext("No gate")

  def gate_line(stage, people, doc) do
    accepted? = AcceptedGate.at?(doc, stage)

    case stage do
      %{"gate" => %{"approvers" => %{"members" => [id]}}} ->
        person = person(people, id)

        if accepted?,
          do: gettext("Gate: change requests accepted, or %{person} approves", person: person),
          else: gettext("Gate: %{person} approves", person: person)

      %{"gate" => %{"approvers" => %{"members" => ids}}} ->
        people = people(people, ids)

        if accepted?,
          do:
            gettext("Gate: change requests accepted, or one of %{people} approves",
              people: people
            ),
          else: gettext("Gate: one of %{people} approves", people: people)

      _any_member ->
        if accepted?,
          do: gettext("Gate: change requests accepted, or a member approves"),
          else: gettext("Gate: a member approves")
    end
  end

  # What the gate that takes a decision says in the stage's panel, as `gate_line/3`.
  @doc false
  def person_gate(stage, doc) do
    if AcceptedGate.at?(doc, stage),
      do: gettext("The change requests are accepted, or a person approves"),
      else: gettext("A person approves before the work item moves on")
  end

  # The name of the person with the user id `id`, or the words for one who left.
  @doc false
  def person(people, id), do: Map.get(people, id) || gettext("a former member")

  # The same at the start of a line or a label: "Former member", as `ApiaryWeb.People`
  # writes it in the history.
  @doc false
  def person_first(people, id), do: Map.get(people, id) || ApiaryWeb.People.former_member()

  defp people(people, ids), do: Enum.map_join(ids, ", ", &person(people, &1))

  # A stage's lanes as its card draws them, in the process document `doc`: one lane for each
  # track that the gates before the stage offer, in the order of the document's `tracks`,
  # with the steps that run on that track. Tracks with the same steps share one lane, and
  # its `tracks` lists their names: "Standard and Fast track". A track that the stage's
  # condition skips has no lane. A stage before any such gate has one lane, with `tracks`
  # nil, of the steps that run while no track is chosen.
  #
  # A step is a workflow, by its id (`workflow`) and, where it differs, its name in
  # `names` (`name`, `Apiary.Stages.workflow_name/2`), with `returns`, the line of its
  # return to an earlier stage, where it has one; or a loop, with its label, its
  # workflows' ids, their names where one differs (`names`) and their returns
  # (`put_loop_returns/4`). Text only. Only a condition on
  # a track decides a lane's steps, as `Apiary.Stages.Runner.unmet/3` reads it: a step with
  # a condition on an input is in every lane.
  @doc false
  def card_lanes(stage, doc, names \\ %{}) do
    case offered_before(doc, stage["id"]) do
      [] ->
        [%{tracks: nil, sequence: steps(stage, doc, nil, names)}]

      offered ->
        offered
        |> Enum.filter(&on_track?(stage, &1))
        |> Enum.reduce([], fn id, lanes ->
          steps = steps(stage, doc, id, names)

          case Enum.find_index(lanes, fn {_ids, other} -> other == steps end) do
            nil -> lanes ++ [{[id], steps}]
            at -> List.update_at(lanes, at, fn {ids, same} -> {ids ++ [id], same} end)
          end
        end)
        |> Enum.map(fn {ids, steps} ->
          %{
            tracks: ApiaryWeb.SourceComponents.joined(Enum.map(ids, &track_name(doc, &1)), :and),
            sequence: steps
          }
        end)
    end
  end

  # The steps of `stage` that run on the track `track`, nil for none chosen. A loop with no
  # workflow on the track is no step.
  defp steps(stage, doc, track, names) do
    for entry <- stage["sequence"] || [],
        on_track?(entry, track),
        step = step(entry, stage, doc, track, names),
        do: step
  end

  # An entry with a "key", as a work item's Executions tab sets it, keeps it: a step's
  # `key`, and a loop's `keys`, one for each of its workflows.
  defp step(%{"loop" => %{"rounds" => rounds, "body" => body}}, stage, _doc, track, names) do
    case for(entry <- body, on_track?(entry, track), do: entry) do
      [] ->
        nil

      entries ->
        %{
          loop:
            ngettext("at most %{number} round", "at most %{number} rounds", rounds,
              number: rounds
            ),
          workflows: Enum.map(entries, &to_string(&1["workflow"]))
        }
        |> put_names(Enum.map(entries, &workflow_name(names, &1)))
        |> put_loop_returns(entries, stage, names)
        |> put_keys(entries)
    end
  end

  defp step(entry, stage, doc, _track, names) do
    %{workflow: to_string(entry["workflow"])}
    |> put_names([workflow_name(names, entry)])
    |> put_returns(earlier_return(entry, stage, doc))
    |> put_key(entry["key"])
  end

  # A step's names, `name` of a workflow and `names` of a loop's, only where one differs
  # from its id: the card shows the id where there is none.
  defp put_names(%{workflow: id} = step, [name]) when name != id, do: Map.put(step, :name, name)

  defp put_names(%{workflows: ids} = step, names) when names != ids,
    do: Map.put(step, :names, names)

  defp put_names(step, _names), do: step

  # The name of an entry's workflow in `names`, else its id.
  defp workflow_name(names, entry),
    do: Apiary.Stages.workflow_name(names, to_string(entry["workflow"]))

  defp put_key(map, key) when is_binary(key), do: Map.put(map, :key, key)
  defp put_key(map, _key), do: map

  defp put_keys(map, entries) do
    keys = Enum.map(entries, & &1["key"])
    if Enum.all?(keys, &is_binary/1), do: Map.put(map, :keys, keys), else: map
  end

  # Whether `item` runs on the track `track`, nil while none is chosen: a `when` on a track
  # needs that track, and an `unless` on a track needs another one or none.
  defp on_track?(item, track),
    do:
      not track_held?(item["when"], track, false) and
        not track_held?(item["unless"], track, true)

  defp track_held?(%{"track" => id}, track, negated) when is_binary(id),
    do: track == id == negated

  defp track_held?(_condition, _track, _negated), do: false

  # A loop's `returns`: the line of each of its workflows with a return to `stage`, the
  # workflow's stage, nil for a workflow with none; no key where no workflow has one. A key
  # to another stage has no line: the editor shows it as an error. With `returns` comes
  # `spoken_returns`, the same lines as the card's label reads them, each a sentence that
  # names its workflow: under a workflow the line needs no name, in the label it does.
  defp put_loop_returns(map, entries, stage, names) do
    limits =
      for entry <- entries do
        case entry["return"] do
          %{"stage" => id} = key -> if id == stage["id"], do: Runner.returns_limit(key)
          _none -> nil
        end
      end

    if Enum.any?(limits) do
      spoken =
        for {entry, limit} <- Enum.zip(entries, limits) do
          limit &&
            ngettext(
              "%{workflow}: returns to this stage, from the start, at most %{count} time",
              "%{workflow}: returns to this stage, from the start, at most %{count} times",
              limit,
              workflow: workflow_name(names, entry)
            )
        end

      map
      |> Map.put(:returns, Enum.map(limits, &(&1 && card_return(:this_stage, &1))))
      |> Map.put(:spoken_returns, spoken)
    else
      map
    end
  end

  defp put_returns(map, nil), do: map
  defp put_returns(map, {name, limit}), do: Map.put(map, :returns, card_return(name, limit))

  # The stage that a workflow entry's return key is set to, by name, and the most returns,
  # when the stage is before `stage` in the process document `doc`, or `{:this_stage,
  # limit}` when it is `stage`; nil for an entry with no key, with no document, and for a
  # key to a later or a removed stage, which the editor shows as an error.
  defp earlier_return(%{"return" => %{"stage" => id} = key}, stage, %{} = doc) do
    earlier = Enum.take_while(process_stages(doc, stage["id"]), &(&1["id"] != stage["id"]))

    cond do
      id == stage["id"] -> {:this_stage, Runner.returns_limit(key)}
      named = Enum.find(earlier, &(&1["id"] == id)) -> {named["name"], Runner.returns_limit(key)}
      true -> nil
    end
  end

  defp earlier_return(_entry, _stage, _doc), do: nil

  # The line under a workflow on its card, and in the card's label for a workflow outside
  # a loop.
  defp card_return(:this_stage, limit),
    do:
      ngettext(
        "Returns to this stage, from the start, at most %{count} time",
        "Returns to this stage, from the start, at most %{count} times",
        limit
      )

  defp card_return(name, limit),
    do:
      ngettext(
        "Returns to %{stage}, at most %{count} time",
        "Returns to %{stage}, at most %{count} times",
        limit,
        stage: name
      )

  # The name the process document `doc` gives the track `id`, else the id.
  @doc false
  def track_name(doc, id) do
    case Enum.find(doc["tracks"] || [], &(&1["id"] == id)) do
      %{"name" => name} -> name
      _none -> id
    end
  end

  # "Offers: Standard, Fast track" for a stage whose gate offers tracks, in the gate's
  # order; nil for a stage that offers none, or with no document.
  @doc false
  def offers(%{"gate" => %{"tracks" => [_ | _] = ids}}, %{} = doc),
    do: gettext("Offers: %{tracks}", tracks: Enum.map_join(ids, ", ", &track_name(doc, &1)))

  def offers(_stage, _doc), do: nil

  # The words of a condition on a track in `when` or `unless` of `item`, a stage, a loop or a
  # workflow entry of the stage `stage_id` in `doc`; nil for an item with none, for a
  # condition on an input (no words here), and with no document.
  #
  #   * a stage: "Skipped on Fast track" for `unless`, "Runs on Fast track." for `when`;
  #   * a loop or entry: "Runs on Fast track." for `when`; for `unless`, "Runs on Standard
  #     only.", with the other tracks that the gates before the stage offer, in the
  #     document's order, and "Skipped on Fast track" when there is none.
  @doc false
  def condition(item, doc, stage_id, kind \\ :part)

  def condition(%{"when" => %{"track" => id}}, %{} = doc, _stage_id, _kind),
    do: gettext("Runs on %{track}.", track: track_name(doc, id))

  def condition(%{"unless" => %{"track" => id}}, %{} = doc, stage_id, kind) do
    others =
      if kind == :part, do: Enum.reject(offered_before(doc, stage_id), &(&1 == id)), else: []

    case others do
      [] ->
        gettext("Skipped on %{track}", track: track_name(doc, id))

      _others ->
        gettext("Runs on %{tracks} only.",
          tracks: ApiaryWeb.SourceComponents.joined(Enum.map(others, &track_name(doc, &1)), :or)
        )
    end
  end

  def condition(_item, _doc, _stage_id, _kind), do: nil

  # The lane of `stage` for a work item on the track `track` (an id), as `card_lanes/3` has
  # it with `tracks` nil, its workflows named in `names`: the steps that run on that track, or for a stage before any gate
  # that offers tracks, those that run while no track is chosen; nil where the stage's
  # condition skips the track.
  @doc false
  def card_lane(stage, doc, track, names \\ %{}) do
    case offered_before(doc, stage["id"]) do
      [] ->
        %{tracks: nil, sequence: steps(stage, doc, nil, names)}

      _offered ->
        if on_track?(stage, track),
          do: %{tracks: nil, sequence: steps(stage, doc, track, names)}
    end
  end

  # The ids of the tracks that the gates before the stage `stage_id` offer, in the order of
  # the document's `tracks`.
  defp offered_before(doc, stage_id) do
    offered =
      doc
      |> process_stages(stage_id)
      |> Enum.take_while(&(&1["id"] != stage_id))
      |> Enum.flat_map(&((&1["gate"] || %{})["tracks"] || []))

    for %{"id" => id} <- doc["tracks"] || [], id in offered, do: id
  end

  # The lines under a workflow entry's row in the editor and the member's panel: "Name: ..."
  # for an entry with a name, then its condition.
  @doc false
  def entry_notes(entry, doc, stage_id) do
    name =
      case entry["name"] do
        name when is_binary(name) and name != "" -> gettext("Name: %{name}", name: name)
        _none -> nil
      end

    Enum.reject([name, condition(entry, doc, stage_id)], &is_nil/1)
  end

  # The words a screen reader reads for a card, in the card's order: its name, its skip line,
  # its handover line, its description, each lane with its tracks, workflows, loops and returns, its gate and
  # the tracks it offers, each in full. A card with no workflow on any lane reads "No
  # workflow" once, as it shows it. `lanes` are the card's lanes where the page drew others
  # than `card_lanes/3`'s, such as a work item's track alone; nil for those.
  @doc false
  def card_label(stage, people, doc \\ nil, lanes \\ nil) do
    lanes = lanes || card_lanes(stage, doc)

    sequence =
      if Enum.all?(lanes, &(&1.sequence == [])) do
        [gettext("No workflow")]
      else
        for lane <- lanes, do: lane_label(lane)
      end

    rest =
      Enum.join(
        Enum.reject(
          sequence ++ [gate_line(stage, people, doc), doc && offers(stage, doc)],
          &(&1 in [nil, false])
        ),
        ". "
      )

    condition =
      case card_condition(stage, doc) do
        nil -> ""
        text -> String.trim_trailing(text, ".") <> ". "
      end

    handover =
      case hands_over(stage) do
        nil -> ""
        text -> text <> " "
      end

    stage["name"] <> ". " <> condition <> handover <> (label_description(stage) || "") <> rest
  end

  # The line on the card of a stage with `hands_over: true` (`Apiary.Processes.hands_over?/1`),
  # from which a work item's change is handed over for review; nil for any other stage.
  @doc false
  def hands_over(stage) do
    if Processes.hands_over?(stage), do: gettext("Hands the change over for review.")
  end

  # The line under a stage's name on its card: "Skipped on Fast track" for its `unless` on a
  # track; nil for none. A `when` on a track has no line there: the stage has only that
  # track's lane, whose heading names it. The stage's panel shows both (`condition/4`).
  @doc false
  def card_condition(stage, doc),
    do: condition(Map.delete(stage, "when"), doc, stage["id"], :stage)

  # A lane as one sentence: its tracks, then its steps. A lane with no tracks is its steps.
  defp lane_label(%{tracks: nil, sequence: steps}), do: steps_label(steps)

  defp lane_label(%{tracks: tracks, sequence: steps}),
    do:
      gettext("%{tracks}: %{steps}",
        tracks: tracks,
        steps: steps_label(steps)
      )

  defp steps_label([]), do: gettext("No workflow")

  defp steps_label(steps) do
    Enum.map_join(steps, ". ", fn
      # The loop with its rounds, then the return of each of its workflows, each a sentence
      # that names its workflow (`spoken_returns`).
      %{loop: loop, workflows: ids} = step ->
        text =
          gettext("a loop of %{workflows}, %{rounds}",
            workflows: Enum.join(Map.get(step, :names) || ids, ", "),
            rounds: loop
          )

        Enum.join([text | Enum.filter(Map.get(step, :spoken_returns) || [], & &1)], ". ")

      %{workflow: id} = step ->
        with_returns(Map.get(step, :name) || id, step)
    end)
  end

  defp with_returns(text, %{returns: line}), do: text <> ". " <> line
  defp with_returns(text, _item), do: text

  # The stage's description as the document has it, plain text; nil for none or a blank one.
  @doc false
  def description(%{"description" => text}) when is_binary(text),
    do: if(String.trim(text) == "", do: nil, else: text)

  def description(_stage), do: nil

  # The description in the card's label, with the ". " that joins the label's parts: one
  # final full stop of the text ends it, and after a final "?" or "!" a space alone.
  defp label_description(stage) do
    case description(stage) do
      nil ->
        nil

      text ->
        text = String.trim(text)

        cond do
          String.ends_with?(text, ".") -> text <> " "
          String.ends_with?(text, ["?", "!"]) -> text <> " "
          true -> text <> ". "
        end
    end
  end

  # The label of the "+" after a stage on the canvas.
  @doc false
  def add_after(name), do: gettext("Add a stage after %{stage}", stage: name)

  # The workflows the harness listed at its last read (`Apiary.Processes.declared_snapshot/1`),
  # with the time of that read; before the first read, that it has not been read. The
  # Qory harness is never read: `qory`, the workflows of its stack, with no time. A stack
  # with none, `core`, reads as any harness that listed none. Each workflow reads as its
  # name in `names` (`Apiary.Stages.workflow_name/2`).
  @doc false
  def workflows_line(snapshot, qory, names \\ %{})

  def workflows_line(_snapshot, [_ | _] = qory, names),
    do: gettext("The Qory harness's workflows: %{names}.", names: joined(qory, names))

  def workflows_line(%{names: [], read_at: at}, _qory, _names),
    do: gettext("The harness listed no workflows %{time}.", time: read_time(at))

  def workflows_line(%{names: ids, read_at: at}, _qory, names),
    do:
      gettext("Workflows the harness listed %{time}: %{names}.",
        time: read_time(at),
        names: joined(ids, names)
      )

  def workflows_line(nil, _qory, _names), do: not_read()

  defp joined(ids, names), do: Enum.map_join(ids, ", ", &Apiary.Stages.workflow_name(names, &1))

  # Before the first read of the harness: the canvas shows no marks, and no stage waits
  # for a workflow.
  @doc false
  def not_read, do: gettext("The harness has not been read yet.")

  # The time of a read in a sentence: "just now", "5 minutes ago", "yesterday, 17:20".
  defp read_time(at), do: ApiaryWeb.Format.time_ago(at, DateTime.utc_now(), case: :inline)

  # A read of the harness that failed, with its cause (`words`): the list stays as the
  # last read left it, with that read's time. Rich text, since the cause can link to
  # support (`ApiaryWeb.Support`); the page shows it, the canvas does not.
  @doc false
  def read_failed(words, %{read_at: at}),
    do:
      rich_gettext("Reading the harness failed, so the list is from the read %{time}. %{cause}",
        time: read_time(at),
        cause: words
      )

  def read_failed(words, nil),
    do: rich_gettext("Reading the harness failed. %{cause}", cause: words)

  # The label of the "+" before the first stage.
  @doc false
  def add_before(name), do: gettext("Add a stage before %{stage}", stage: name)

  # A workflow the harness does not list under `workflows` (spec addition 2): the red
  # cross's line. On the Workflows page, `:workspace` for a harness repository and
  # `:qory_workspace` for the Qory harness; `:qory` for the Qory harness on Instance
  # settings › Workspace types. On the Workflows page a reader who may not edit (`may`
  # false) reads only what it means: the fix is the editor's.
  @doc false
  def undeclared(stage_name, workflow, harness \\ :workspace, may \\ true)

  def undeclared(stage_name, workflow, harness, false)
      when harness in [:workspace, :qory_workspace],
      do:
        gettext("%{stage} waits and starts no run: the harness does not list %{workflow}.",
          stage: stage_name,
          workflow: workflow
        )

  def undeclared(stage_name, workflow, :workspace, _may),
    do:
      gettext(
        "List %{workflow} under workflows in the harness's qory-stack.yaml, or choose another workflow for %{stage}. Until then, %{stage} waits and starts no run.",
        stage: stage_name,
        workflow: workflow
      )

  def undeclared(stage_name, workflow, :qory_workspace, _may),
    do:
      gettext(
        "Choose another workflow for %{stage}. To keep %{workflow}, change the harness in Workspace settings › Harness to one that lists it under workflows. The Qory harness does not list %{workflow}, so %{stage} waits and starts no run.",
        stage: stage_name,
        workflow: workflow
      )

  def undeclared(stage_name, workflow, :qory, _may),
    do:
      gettext(
        "Choose another workflow for %{stage}, or list %{workflow} in the harness of each workspace of this type. The Qory harness does not list %{workflow}. A workspace on the Qory harness waits at %{stage} once an owner or admin opens its Workflows page, or someone uses Check again on a work item.",
        stage: stage_name,
        workflow: workflow
      )

  # A workflow's mark, in words beside the check or the cross: a check for a name a stage
  # may run (`Apiary.Processes.declared_workflows/1`: the Qory harness's names, the names
  # the harness listed at its last read, and the workflows saved on the Harness page), a
  # cross for any other.
  @doc false
  def mark_text(true), do: gettext("A stage can run it")
  def mark_text(false), do: gettext("Not in the harness")

  # The same with the workflow's name, for a mark on a card.
  @doc false
  def mark_label(workflow, true),
    do: gettext("%{workflow}: a stage can run it", workflow: workflow)

  def mark_label(workflow, false),
    do: gettext("%{workflow}: not in the harness", workflow: workflow)

  # A sent workflow name that breaks the schema's pattern, under its field.
  @doc false
  def workflow_refused,
    do:
      gettext(
        "Write a workflow name of lower-case letters, digits and hyphens that starts with a letter, at most 55 characters."
      )

  @doc false
  def missing_type(stage_name, type),
    do:
      gettext("%{stage} uses the type %{type}, which this workspace does not have.",
        stage: stage_name,
        type: type
      )

  @doc false
  def input_not_output(stage_name, type),
    do:
      gettext(
        "%{stage} needs %{type} as an input, and no stage before %{stage} lists it as an output.",
        stage: stage_name,
        type: type
      )

  # One change between two versions (`Apiary.Processes.diff/2`), in plain words. A stage's
  # name is the newer document's, else the older one's for a removed stage.
  @doc false
  def change(change, older, newer, people \\ %{})

  def change({:stage_added, _id, %{name: name}}, _older, _newer, _people),
    do: gettext("Added the stage %{name}.", name: name)

  def change({:stage_removed, _id, %{name: name}}, _older, _newer, _people),
    do: gettext("Removed the stage %{name}.", name: name)

  def change({:stage_renamed, _id, %{from: from, to: to}}, _older, _newer, _people),
    do: gettext("Renamed the stage %{from} to %{name}.", from: from, name: to)

  def change({:stage_moved, id, %{from: from, to: to}}, _older, newer, _people),
    do:
      gettext("Moved %{name} from place %{from} to place %{to}.",
        name: name(newer, id),
        from: from + 1,
        to: to + 1
      )

  def change({:description_changed, id, _detail}, _older, newer, _people),
    do: gettext("Changed the description of %{name}.", name: name(newer, id))

  def change({:sequence_changed, id, _detail}, _older, newer, _people),
    do: gettext("Changed the sequence of %{name}.", name: name(newer, id))

  def change({:inputs_changed, id, _detail}, _older, newer, _people),
    do: gettext("Changed the inputs of %{name}.", name: name(newer, id))

  def change({:outputs_changed, id, _detail}, _older, newer, _people),
    do: gettext("Changed the outputs of %{name}.", name: name(newer, id))

  def change({:tracks_changed, _id, _detail}, _older, _newer, _people),
    do: gettext("Tracks changed.")

  def change({:process_added, _id, %{name: name}}, _older, _newer, _people),
    do: gettext("%{process} added.", process: name)

  def change({:process_removed, _id, %{name: name}}, _older, _newer, _people),
    do: gettext("%{process} removed.", process: name)

  def change({:process_order_changed, _id, _detail}, _older, _newer, _people),
    do: gettext("Process order changed.")

  def change({:process_start_changed, _id, %{name: name}}, _older, _newer, _people),
    do: gettext("%{process}: start or limits changed.", process: name)

  def change({:condition_changed, id, _detail}, _older, newer, _people),
    do: gettext("%{stage}: condition changed.", stage: name(newer, id))

  def change({:gate_changed, id, _detail}, older, newer, people) do
    stage = Processes.stage(newer, id) || %{}
    name = stage["name"]

    line =
      case stage["gate"] do
        %{"kind" => "none"} ->
          gettext("Changed the gate of %{name}: no gate.", name: name)

        %{"approvers" => %{"members" => [person]}} ->
          gettext("Changed the gate of %{name}: %{person} approves.",
            name: name,
            person: person(people, person)
          )

        %{"approvers" => %{"members" => ids}} ->
          gettext("Changed the gate of %{name}: one of %{people} approves.",
            name: name,
            people: people(people, ids)
          )

        _members ->
          gettext("Changed the gate of %{name}: any member approves.", name: name)
      end

    # A gate that offers tracks adds them: "... any member approves. Offers: A, B."; a gate
    # that stops offering them says so.
    case {offers(stage, newer), offers(Processes.stage(older, id) || %{}, older)} do
      {nil, nil} -> line
      {nil, _before} -> line <> " " <> gettext("Offers no track.")
      {offers, _before} -> line <> " " <> offers <> "."
    end
  end

  # The document's "Default machine type" before and after: "Default" for `default` or
  # none, else the type's name. The line has no type name for "Default": a version does
  # not record which type was the default when it was saved.
  def change({:machine_changed, _id, %{from: from, to: to}}, _older, _newer, _people),
    do:
      gettext("Changed the default machine type from %{from} to %{to}.",
        from: machine_words(from),
        to: machine_words(to)
      )

  defp machine_words(value) when value in [nil, "", "default"], do: gettext("Default")
  defp machine_words(value), do: value

  defp name(doc, id), do: (Processes.stage(doc, id) || %{})["name"]

  @doc false
  # qory_type_settings/0 is the line for a schema of type settings in the Qory harness
  # that fails a value the workspace's runs can have, on Update from harness and on the
  # Workflows page: the person cannot change the Qory harness.
  @spec qory_type_settings() :: String.t()
  def qory_type_settings,
    do:
      gettext(
        "Contact support. The Qory harness has a process that Qory Apiary cannot use, so you cannot save changes until support fixes it."
      )

  # Why a save was refused: `:forbidden`, or an error of `Apiary.Processes.validate/1`,
  # `%{path, error, detail}`, with the place in the document as JSV writes it. A workflow
  # reads as its name in `names` (`Apiary.Stages.workflow_name/2`).
  @doc false
  def refusal(error, doc, names \\ %{})

  def refusal(:forbidden, _doc, _names),
    do: gettext("Only owners and admins can change the stages.")

  def refusal(%{error: :unchanged}, _doc, _names),
    do: gettext("Nothing to save: the stages are the same as in the version you started from.")

  def refusal(%{error: :too_large}, _doc, _names),
    do: gettext("The process is too large to save. Remove stages or entries, then save again.")

  # A type's process lists no people (`Apiary.Processes.TypeTemplates.save/4`).
  def refusal(%{error: :named_approvers}, _doc, _names),
    do:
      gettext(
        "A workspace type has no members to name. Choose \"A person approves before the work item moves on.\""
      )

  def refusal(%{error: :duplicate_stage_id}, _doc, _names),
    do: gettext("Two stages have the same id. Reload the page, then make the change again.")

  # A condition that no earlier stage can meet, in `when` or `unless` on a stage, an input,
  # a loop or a workflow entry, or in `when` on an output, at a place such as
  # `#/stages/1/sequence/0/loop/body/1/when/input` or `#/stages/2/unless/track`.
  def refusal(%{error: :condition_input, path: path, detail: type}, doc, names)
      when is_binary(path) do
    {stage, _field} = place(path, doc)

    case condition_subject(doc, path) do
      {:workflow, workflow} ->
        gettext(
          "Remove the condition on %{workflow} in %{stage}, or add an earlier stage that makes %{type}.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          stage: stage,
          type: type
        )

      {:output, output} ->
        gettext(
          "Remove the condition on the output %{output} in %{stage}, or add an earlier stage that makes %{type}.",
          output: output,
          stage: stage,
          type: type
        )

      {:input, input} ->
        gettext(
          "Remove the condition on the input %{input} in %{stage}, or add an earlier stage that makes %{type}.",
          input: input,
          stage: stage,
          type: type
        )

      :loop ->
        gettext(
          "Remove the condition on a loop in %{stage}, or add an earlier stage that makes %{type}.",
          stage: stage,
          type: type
        )

      :stage ->
        gettext(
          "Remove the condition on %{stage}, or add an earlier stage that makes %{type}.",
          stage: stage,
          type: type
        )

      nil ->
        gettext("%{stage}: a value is not valid. Check the stage, then save again.",
          stage: stage
        )
    end
  end

  # `changed: true` in a condition on an item that is no workflow entry.
  def refusal(%{error: :condition_changed_entry_only}, _doc, _names),
    do:
      gettext("Move `changed: true` to a workflow entry: only an entry has runs to compare with.")

  # `{feedback: new}` in a condition on an item that is no workflow entry.
  def refusal(%{error: :condition_feedback_entry_only}, _doc, _names),
    do: gettext("Move `feedback: new` to a workflow entry: only an entry starts a run.")

  def refusal(%{error: :condition_track, path: path, detail: track}, doc, names)
      when is_binary(path) do
    {stage, _field} = place(path, doc)

    case condition_subject(doc, path) do
      {:workflow, workflow} ->
        gettext(
          "Remove the condition on %{workflow} in %{stage}, or let an earlier stage offer the track %{track} at its gate.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          stage: stage,
          track: track
        )

      {:input, input} ->
        gettext(
          "Remove the condition on the input %{input} in %{stage}, or let an earlier stage offer the track %{track} at its gate.",
          input: input,
          stage: stage,
          track: track
        )

      :loop ->
        gettext(
          "Remove the condition on a loop in %{stage}, or let an earlier stage offer the track %{track} at its gate.",
          stage: stage,
          track: track
        )

      :stage ->
        gettext(
          "Remove the condition on %{stage}, or let an earlier stage offer the track %{track} at its gate.",
          stage: stage,
          track: track
        )

      _other ->
        gettext("%{stage}: a value is not valid. Check the stage, then save again.",
          stage: stage
        )
    end
  end

  # A stage, an input, a loop or a workflow entry with both `when` and `unless`, at its place.
  def refusal(%{error: :condition_both, path: path}, doc, names) when is_binary(path) do
    {stage, _field} = place(path, doc)

    case condition_subject(doc, path) do
      {:workflow, workflow} ->
        gettext(
          "Keep one condition on %{workflow} in %{stage}: remove its when or its unless.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          stage: stage
        )

      {:input, input} ->
        gettext(
          "Keep one condition on the input %{input} in %{stage}: remove its when or its unless.",
          input: input,
          stage: stage
        )

      :loop ->
        gettext("Keep one condition on a loop in %{stage}: remove its when or its unless.",
          stage: stage
        )

      :stage ->
        gettext("Keep one condition on %{stage}: remove its when or its unless.", stage: stage)

      _other ->
        gettext("%{stage}: a value is not valid. Check the stage, then save again.",
          stage: stage
        )
    end
  end

  # An output of a type that Qory Apiary alone writes.
  def refusal(%{error: :output_not_allowed, path: path, detail: type}, doc, _names) do
    {stage, _field} = place(path, doc)

    gettext("Remove the output %{type} from %{stage}: only Qory Apiary writes it.",
      type: type,
      stage: stage
    )
  end

  def refusal(%{error: :duplicate_track_id, detail: track}, _doc, _names),
    do: gettext("Give each track a different id. Two tracks have the id %{track}.", track: track)

  # A gate that offers a track id the process does not declare in its `tracks`.
  def refusal(%{error: :gate_track, path: path, detail: track}, doc, _names) do
    {stage, _field} = place(path, doc)

    gettext(
      "Remove the track %{track} from the gate of %{stage}, or add it to the tracks of the process.",
      track: track,
      stage: stage
    )
  end

  # A stage with `shared_run: true` whose workflow has no model choice, while its runs can
  # start on a provider that the workflow's runtime cannot use
  # (`Apiary.Processes.shared_models/3`).
  def refusal(
        %{error: :model_choice_missing, detail: {_kind, workflow, runtime, provider}},
        _doc,
        names
      ),
      do:
        gettext(
          "Choose a model for %{workflow}. Without one, it runs on %{runtime}, and this stage can start on %{provider}, which %{runtime} cannot use.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          runtime: runtime,
          provider: provider
        )

  # A stage with `shared_run: true` whose workflow's session would have no key in the
  # run (`Apiary.Processes.shared_models/3`): the first workflow has no model choice and
  # runs on the machine's local model provider credential; its provider has no model key;
  # or its runtime uses another API of the provider that an earlier workflow uses.
  def refusal(%{error: :session_key_missing, detail: {_kind, :machine, first}}, _doc, names),
    do:
      gettext(
        "Choose a model for %{first}, or remove the model choices of the later workflows. Without a model, %{first} runs on the machine's local model provider credential, so later workflows get no model provider credential.",
        first: Apiary.Stages.workflow_name(names, first)
      )

  def refusal(
        %{error: :session_key_missing, detail: {_kind, :no_key, workflow, provider}},
        _doc,
        names
      ),
      do:
        gettext(
          "Add a model key to %{provider}, or choose a model of another provider for %{workflow}. %{provider} has no model key.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          provider: provider
        )

  def refusal(
        %{
          error: :session_key_missing,
          detail: {_kind, :other_api, workflow, api, provider, earlier}
        },
        _doc,
        names
      ),
      do:
        gettext(
          "Choose a model for %{workflow} that uses the %{api} API of %{provider}, as %{earlier} does, or a model of another provider. One run uses one API of each provider.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          api: api,
          provider: provider,
          earlier: Apiary.Stages.workflow_name(names, earlier)
        )

  # A stage with `shared_run: true` whose workflows use more than 6 model providers.
  def refusal(%{error: :too_many_providers, detail: {_kind, count, providers}}, _doc, _names),
    do:
      gettext(
        "Use at most 6 model providers in one stage. Its workflows use %{count}: %{providers}.",
        count: count,
        providers: Enum.join(providers, ", ")
      )

  # A workflow entry of a stage with `shared_run: true` whose access level makes a mix that
  # one run cannot have, or whose machine type differs from the stage's first entry
  # (`Apiary.Processes.validate/2`); where the harness's level for a workflow lowers its
  # entry's, that workflow, its level, and the level another workflow runs with.
  def refusal(%{error: :shared_run_differs, path: path, detail: kind}, doc, names) do
    {stage, _field} = place(path, doc)

    case kind do
      {:access, workflow, level, other} ->
        gettext(
          "Move %{workflow} to a separate stage in Workspace settings › Workflows, or ask whoever keeps the harness to give it %{other} access. %{workflow} runs with %{level} access, because its harness sets %{level}.",
          workflow: Apiary.Stages.workflow_name(names, workflow),
          level: level,
          other: other
        )

      :access ->
        gettext(
          "Give the workflows in %{stage} one access level, or read beside one other level. They run one after the other on one machine.",
          stage: stage
        )

      :machine ->
        gettext(
          "Give every workflow in %{stage} the same machine type. The workflows of %{stage} run one after the other on one machine.",
          stage: stage
        )
    end
  end

  # A schema of type settings in process.yaml that fails a value the workspace's runs can
  # have (`Apiary.Processes.check_type_settings/2`): the value as JSON, and why it fails.
  def refusal(%{error: :type_settings_schema, detail: {value, words}}, _doc, _names),
    do:
      gettext(
        "Change type_settings.json_schema in process.yaml so that it accepts %{value}. The schema fails it: %{error}.",
        value: settings_json(value),
        error: words
      )

  def refusal(%{error: error, path: path} = refused, doc, _names) do
    {stage, field} = place(path, doc)
    error_detail = refused[:detail]

    cond do
      error == :duplicate_stage_name ->
        gettext("Two stages have the name %{stage}. Give each stage a different name.",
          stage: stage
        )

      error == :return_not_earlier ->
        return_refused()

      error == :return_in_loop_other_stage ->
        loop_return_refused()

      field == "name" ->
        gettext("Give every stage a name of 1 to 60 characters.")

      field == "sequence" and bad_entry_name?(doc, path) ->
        gettext(
          "Give a workflow in %{stage} a name of 1 to 60 characters, or remove its name.",
          stage: stage
        )

      String.contains?(path, "machine") ->
        machine_refused()

      path == "#/tracks" and error_detail == :maxItems ->
        gettext("Keep at most 10 tracks in the process.")

      String.starts_with?(path, "#/tracks") and String.ends_with?(path, "/description") ->
        gettext("Shorten the description of %{track} to at most 500 characters.",
          track: track_at(doc, path)
        )

      String.starts_with?(path, "#/tracks") ->
        gettext(
          "Give every track an id of at most 40 lower-case letters, digits and hyphens, such as small-change, and a name of 1 to 60 characters."
        )

      error == :gate_none_tracks ->
        gettext(
          "Remove the tracks from the gate of %{stage}, or let a person approve at it. A gate with no approval offers no track.",
          stage: stage
        )

      String.ends_with?(path, "/gate/tracks") and error_detail == :uniqueItems ->
        gettext("List each track once in the gate of %{stage}.", stage: stage)

      String.ends_with?(path, "/gate/tracks") and error_detail == :maxItems ->
        gettext("Offer at most 10 tracks at the gate of %{stage}.", stage: stage)

      String.contains?(path, "/gate/tracks") ->
        gettext(
          "Write each track of the gate of %{stage} as an id of lower-case words joined by hyphens, such as small-change.",
          stage: stage
        )

      String.contains?(path, "approvers") ->
        gettext("%{stage}: choose at least one member who approves, or let any member approve.",
          stage: stage
        )

      field in ["sequence", "inputs", "outputs"] and error_detail == :maxItems ->
        gettext("%{stage}: keep at most 20 entries in each list.", stage: stage)

      field == "sequence" and Draft.loop_too_long?(Draft.entry_at(doc, path)) ->
        gettext("%{stage}: keep at most 10 workflows in a loop.", stage: stage)

      true ->
        gettext("%{stage}: a value is not valid. Check the stage, then save again.",
          stage: stage
        )
    end
  end

  # Whether the entry at `path`, or a workflow in the loop there, has a `name` that is not a
  # text of 1 to 60 characters.
  defp bad_entry_name?(doc, path) do
    case Draft.entry_at(doc, path) do
      %{"loop" => %{"body" => body}} -> Enum.any?(body, &bad_name?/1)
      %{} = entry -> bad_name?(entry)
      _other -> false
    end
  end

  defp bad_name?(%{"name" => name}),
    do: not (is_binary(name) and length(String.codepoints(name)) in 1..60 and name =~ ~r/\S/)

  defp bad_name?(_entry), do: false

  # The banner's line for a stage with rows that show a refused machine type
  # (`Editor.banner/1`).
  @doc false
  def fields_marked(name) do
    name = if String.trim(name) != "", do: name, else: gettext("A stage")
    gettext("%{stage}: fix the fields marked below.", stage: name)
  end

  # A machine type that the schema's pattern or the instance's list does not take, for the
  # default's and a workflow's.
  @doc false
  def machine_refused, do: gettext("Choose a machine type from the list.")

  # A workflow entry whose key no machine type has: the line of its closed row. A reader
  # who may not pick a type (`may` false) reads the fact alone.
  @doc false
  def machine_missing_line(key, may \\ true)

  def machine_missing_line(key, true),
    do: gettext("Pick a machine type: no type has the key %{key}.", key: key)

  def machine_missing_line(key, false),
    do: gettext("No machine type has the key %{key}.", key: key)

  # The same, in the notice beside its picker, after the bold "Draft the page: pick a
  # machine type.": where the key came from. `from_update` where the process came from an
  # update from the harness. `machine_fallback/2` is the sentence after it.
  @doc false
  def machine_missing(key, false),
    do:
      rich_gettext(
        "The %{file} this workspace was made from sets %{setting}, and this Qory Apiary has no machine type with the key %{key}.",
        file: {:m, "process.yaml"},
        setting: {:m, "machine: " <> key},
        key: {:m, key}
      )

  def machine_missing(key, true),
    do:
      rich_gettext(
        "The %{file} of the last update from the harness sets %{setting}, and this Qory Apiary has no machine type with the key %{key}.",
        file: {:m, "process.yaml"},
        setting: {:m, "machine: " <> key},
        key: {:m, key}
      )

  # The notice's last sentence: the type the runs start on, `fallback`, by name. It is the
  # whole notice for a reader who may not pick a type (`may` false), with no word of
  # picking one.
  @doc false
  def machine_fallback(workflow, fallback, may \\ true)

  def machine_fallback(workflow, fallback, true),
    do:
      gettext("Until you pick one, %{workflow} runs on the default type, %{fallback}.",
        workflow: workflow,
        fallback: fallback
      )

  def machine_fallback(workflow, fallback, false),
    do:
      gettext("%{workflow} runs on the default type, %{fallback}.",
        workflow: workflow,
        fallback: fallback
      )

  # The line under a workflow's "Returns at most" (choice 10): the return after `limit`
  # returns escalates, named by its place, from the second (a limit of 1) to the eleventh
  # (a limit of 10, the schema's most).
  @doc false
  def return_line(1), do: gettext("At the second return, Qory Apiary escalates to a member.")
  def return_line(2), do: gettext("At the third return, Qory Apiary escalates to a member.")
  def return_line(3), do: gettext("At the fourth return, Qory Apiary escalates to a member.")
  def return_line(4), do: gettext("At the fifth return, Qory Apiary escalates to a member.")
  def return_line(5), do: gettext("At the sixth return, Qory Apiary escalates to a member.")
  def return_line(6), do: gettext("At the seventh return, Qory Apiary escalates to a member.")
  def return_line(7), do: gettext("At the eighth return, Qory Apiary escalates to a member.")
  def return_line(8), do: gettext("At the ninth return, Qory Apiary escalates to a member.")
  def return_line(9), do: gettext("At the tenth return, Qory Apiary escalates to a member.")
  def return_line(10), do: gettext("At the eleventh return, Qory Apiary escalates to a member.")

  # Remove loop refused: the loop's condition cannot move onto `workflow`, which has one.
  @doc false
  def loop_kept(workflow),
    do:
      gettext(
        "Keep this loop. Its condition cannot move to %{workflow}, which has a condition already.",
        workflow: workflow
      )

  # A loop's rounds outside 1 to 10, under the field.
  @doc false
  def rounds_refused, do: gettext("Give the loop 1 to 10 rounds.")

  # A workflow's "Returns at most" outside 1 to 10 (choice 10), under the field.
  @doc false
  def returns_refused, do: gettext("Enter 1 to 10 returns.")

  # A return key set to a stage after the entry's stage, or to a removed stage (choice
  # 10): in the return field, and for a save that fails.
  @doc false
  def return_refused, do: gettext("Pick this stage or an earlier one.")

  # A return key of a workflow in a loop that is set to another stage than the workflow's:
  # in the return field, and for a save that fails.
  @doc false
  def loop_return_refused, do: gettext("In a loop, pick this stage or Do not return.")

  # A refusal that means the page was behind the versions: a trial dropped or made current
  # in another tab or by another person, or a version gone.
  @doc false
  def stale,
    do:
      gettext(
        "The versions changed since this page loaded, so nothing was changed. The page shows them again; check them, then try again."
      )

  # A save from the harness, or a trial of it made current, where the workspace's harness
  # choice changed after the person read the difference (`Apiary.Processes.HarnessUpdate`).
  @doc false
  def choice_changed,
    do:
      gettext(
        "Press Update from harness again. The harness choice changed after you opened this difference."
      )

  # A trial from the harness made current, with a stack to copy into the harness the
  # organisation shares.
  @doc false
  def shared_stack_make_current,
    do:
      gettext(
        "Change the stack of the harness your organisation shares, then press Make current again. Every workspace that takes that harness uses its stack."
      )

  # A save from the harness, or a trial of it made current, with a stack to copy into the
  # harness the organisation shares (`Apiary.Processes.HarnessUpdate`).
  @doc false
  def shared_stack,
    do:
      gettext(
        "Change the stack of the harness your organisation shares, then save again. Every workspace that takes that harness uses its stack."
      )

  @doc false
  def trial_exists(trial),
    do:
      gettext(
        "Version %{number} is already a trial. Make it current or drop it, then save another trial.",
        number: trial.number
      )

  # The name of the track at a place such as `#/tracks/1/description`, else its id, else
  # "a track".
  defp track_at(doc, path) do
    with [_all, index] <- Regex.run(~r{^#/tracks/(\d+)}, path),
         %{} = track <- Enum.at(doc["tracks"] || [], String.to_integer(index)) do
      [track["name"], track["id"]]
      |> Enum.find(&(is_binary(&1) and String.trim(&1) != ""))
      |> Kernel.||(gettext("a track"))
    else
      _none -> gettext("a track")
    end
  end

  # The stage's name and the field under it, of a place such as `#/stages/1/name`, or
  # `#/processes/0/stages/1/name` in a v2 document.
  defp place(path, doc) when is_binary(path) do
    case Draft.stage_at(doc, path) do
      {stage, rest} ->
        name = stage["name"]
        name = if is_binary(name) and String.trim(name) != "", do: name, else: gettext("A stage")
        {name, List.first(Regex.run(~r{^/([a-z_]+)}, rest, capture: :all_but_first) || [])}

      nil ->
        {gettext("The process"), nil}
    end
  end

  defp place(_path, _doc), do: {gettext("The process"), nil}

  # What has the condition at `path`, a place such as `#/stages/1/outputs/0/when/input`:
  # `{:workflow, name}`, `{:output, type}`, `{:input, type}`, `:loop` or `:stage`; nil where the
  # document has nothing there.
  defp condition_subject(doc, path) do
    holder = String.replace(path, ~r{/(when|unless)/(input|track)$}, "")

    case {document_at(doc, holder), String.contains?(holder, "/outputs/"),
          String.contains?(holder, "/inputs/")} do
      {%{"workflow" => workflow}, _output, _input} when is_binary(workflow) ->
        {:workflow, workflow}

      {%{"type" => type}, true, _input} when is_binary(type) ->
        {:output, type}

      {%{"type" => type}, _output, true} when is_binary(type) ->
        {:input, type}

      {%{"loop" => _loop}, _output, _input} ->
        :loop

      {%{"sequence" => _sequence}, _output, _input} ->
        :stage

      _other ->
        nil
    end
  end

  defp document_at(doc, place) do
    place
    |> String.replace_prefix("#/", "")
    |> String.split("/")
    |> Enum.reduce_while(doc, fn key, at ->
      case {at, Integer.parse(key)} do
        {list, {index, ""}} when is_list(list) -> {:cont, Enum.at(list, index)}
        {map, _not_index} when is_map(map) -> {:cont, Map.get(map, key)}
        _other -> {:halt, nil}
      end
    end)
  end

  # A flat map of type settings as JSON with a space after each colon and comma, as a
  # person writes it: `{"full_suite": false}`.
  defp settings_json(value) when is_map(value) do
    members =
      value
      |> Enum.sort()
      |> Enum.map_join(", ", fn {key, member} ->
        Jason.encode!(key) <> ": " <> Jason.encode!(member)
      end)

    "{" <> members <> "}"
  end
end

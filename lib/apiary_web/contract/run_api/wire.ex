defmodule ApiaryWeb.Contract.RunApi.Wire do
  @moduledoc false

  # The run API's answers as JSON, each member in a fixed order (`Jason.OrderedObject`),
  # from what the workflow model's modules return (`ApiaryWeb.Contract.RunApi.Boundary`).
  # Only the members listed here are written: a field the modules add is never sent to a
  # run until it is listed here.
  #
  # - `work_item/2`: the work item as a run reads it: its take in at the read
  #   (`work_items.take_in`, as `take_in.number`), the ticket, the instruction and the
  #   comments as Explore's input has them
  #   (`Apiary.Dispatches.Inputs.explore/4`, within its 768 KiB with the oldest comments
  #   left out), then the stage with its name in the run contract (`slug`), its inputs,
  #   its outputs with each check result, the newest verdict with its points, the stage's
  #   gaps (why it waits for a workflow, or the failed checks that started its round), the
  #   work item's notes and the commits its earlier runs pushed (`pushed_commits`).
  # - `index/1`: every artifact of the work item with its versions, each version's files,
  #   writer, approvals (by a person, or `automatic` at a gate `none`), whether a run a
  #   member cancelled wrote it, whether it is a withdrawal, and the person's note that
  #   asked for it with the note's time (`Apiary.Stages.artifact_index/1`).
  # - `version/3`: a version as a push returns it.
  # - `findings/3`: the findings of the run's work item on the run's target and the base
  #   of that target (`Apiary.Findings.list/3`, `Apiary.Findings.bases/2`), as the run
  #   contract's `findings.schema.json` has them, with each stage by its name in the
  #   contract (`Apiary.Findings.stage_names/1`). The actor of a person's event has no
  #   name.
  # - `findings_posted/3`: the answer to a batch of findings events: the id of each raise by
  #   its ref, and the count of open blocking findings of each stage that owns a finding
  #   (`findings-post-answer.schema.json`).
  # - `next_session/1`: the result of a next-session request
  #   (`Apiary.Stages.next_session/2`): `next`, then, for a next session, `session`,
  #   `workflow`, `model_choice`, `model_provider_credential_name`, `time_limit_minutes`,
  #   `type_settings` and `inputs`, each member that is nil left out.
  #
  # A person is written by name, as Explore's input writes a person
  # (`Apiary.Dispatches.Inputs.person_name/1`); a run by its run id.

  import Ecto.Query, only: [from: 2]

  alias Apiary.Repo
  alias Apiary.Dispatches.{DispatchRun, Inputs}
  alias Apiary.Findings
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Lingo.Domain
  alias ApiaryWeb.Contract.RunApi.Boundary

  @wire_version 1

  # The members of Explore's input that the work item's answer takes, in this order.
  @from_explore ~w(ticket instruction comments comments_omitted)

  @spec work_item(map, Jason.OrderedObject.t() | nil) ::
          {:ok, Jason.OrderedObject.t()} | {:error, :ticket_gone | :inputs_invalid}
  def work_item(%{run: run, dispatch_run: dispatch_run, work_item: work_item}, verdict) do
    explore =
      Inputs.explore(
        work_item,
        dispatch_run,
        %{domain: Domain.name(work_item.workspace), target: nil},
        Inputs.max_bytes()
      )

    with {:ok, inputs} <- explore do
      status = Boundary.status(work_item, dispatch_run)
      stage = get(status, :stage)
      stage_id = stage_value(stage, :id)
      # The process document of the run's version, read once for the stages, and the
      # stage's slug and lock; nil for a run with no process version, in no stage.
      document =
        if stage_id || dispatch_run.process_version_id,
          do: Boundary.process_document(work_item, dispatch_run)

      {:ok,
       object(
         [
           {"version", @wire_version},
           {"work_item",
            object([
              {"id", work_item.public_id},
              {"number", work_item.number},
              {"url", Apiary.WorkItems.stable_url(work_item)},
              {"take_in", object([{"number", work_item.take_in}])}
            ])},
           {"run",
            object([
              {"id", run.node_run_id},
              {"number", run.number},
              {"workflow", Boundary.workflow(dispatch_run)},
              {"round", Boundary.round(dispatch_run)}
            ])},
           {"stage",
            object([
              {"id", stage_id || Boundary.stage_id(dispatch_run)},
              {"name", stage_value(stage, :name)},
              {"slug", slug(document, stage_id)},
              {"round", get(status, :round)},
              {"rounds", get(status, :rounds)},
              {"state", text(get(status, :state))},
              {"criteria_locked", Boundary.criteria_locked?(document, stage_id)}
            ])},
           {"stages", stage_ids(dispatch_run.process_version_id && document)},
           {"inputs", Enum.map(Boundary.inputs(work_item, dispatch_run) || [], &input/1)},
           {"outputs", Enum.map(get(status, :outputs) || [], &output/1)},
           {"verdict", verdict},
           {"gaps", get(status, :gaps)}
         ] ++
           Enum.filter(inputs.values, fn {key, _value} -> key in @from_explore end) ++
           [
             {"notes", notes(Boundary.notes(work_item))},
             {"pushed_commits", pushed_commits(Boundary.pushed_commits(work_item, run))}
           ]
       )}
    end
  end

  # The ids of the process document's stages, in its order; `[]` for no document.
  defp stage_ids(%{"stages" => stages}) when is_list(stages),
    do: for(%{"id" => id} <- stages, do: id)

  defp stage_ids(_document), do: []

  # The commits the work item's earlier runs reported pushing, in the order of the run's
  # number and then the order the run reported them, each with the collection of the
  # reporting run's target; `[]` for none.
  defp pushed_commits(entries) do
    Enum.map(entries, fn entry ->
      object([
        {"collection", entry.collection},
        {"system", entry.system},
        {"path", entry.path},
        {"commit", entry.commit},
        {"run_id", entry.run_id},
        {"stage_id", entry.stage_id},
        {"cancelled", entry.cancelled},
        {"at", time(entry.at)}
      ])
    end)
  end

  # The name of the work item's stage in the run contract, the one POST findings takes
  # (`Apiary.Findings.stage_name/2`) in the work item's process document; nil for a work
  # item in no stage.
  defp slug(_document, nil), do: nil
  defp slug(document, stage_id), do: Findings.stage_name(document, stage_id)

  # The stage as `Apiary.Stages.status/1` returns it: the stage of the process document,
  # a map with its `id` and `name`, or its name alone.
  defp stage_value(stage, key) when is_map(stage), do: get(stage, key)
  defp stage_value(stage, :name) when is_binary(stage), do: stage
  defp stage_value(_stage, _key), do: nil

  # An input has `from` only for a version of a stage the work item left by a person's
  # move to an earlier stage (`"move"`), or a verdict or verification that the run which
  # returned the work item made (`"return"`) (`Apiary.Stages.inputs/1`).
  defp input(input) do
    object(
      [
        {"type", get(input, :type)},
        {"required", get(input, :required) == true},
        {"version", ref(get(input, :version))}
      ] ++ from_entry(get(input, :from))
    )
  end

  defp from_entry(:move), do: [{"from", "move"}]
  defp from_entry(:return), do: [{"from", "return"}]
  defp from_entry(_none), do: []

  defp output(output) do
    object([
      {"type", get(output, :type)},
      {"required", get(output, :required) == true},
      {"version", ref(get(output, :version))},
      {"check", text(get(output, :check))}
    ])
  end

  # verdict/2 is the newest verdict as the work item's answer has it: its value, its
  # points (`{text, action, question?, fix?}`, nil for none) and its version, or nil for
  # none. `workflow` is the workflow whose session pushed the version, `draft_version`
  # the version of the change request that the session worked on, and `stage` the stage
  # of the version; a version without one has no such member.
  @spec verdict(map | nil, map | nil) :: Jason.OrderedObject.t() | nil
  def verdict(nil, _content), do: nil

  def verdict(version, content) do
    content = if is_map(content), do: content, else: %{}

    object(
      [
        {"verdict", Map.get(content, "verdict")},
        {"points", points(Map.get(content, "points"))},
        {"version", ref(version)}
      ] ++
        present("workflow", get(version, :workflow)) ++
        present("draft_version", get(version, :draft_version)) ++
        present("stage", get(version, :stage_id))
    )
  end

  # A member that the object has only where it has a value.
  defp present(_name, nil), do: []
  defp present(name, value), do: [{name, value}]

  defp points(points) when is_list(points) do
    for %{} = point <- points do
      object(
        [{"text", point["text"]}, {"action", point["action"]}] ++
          for(key <- ~w(question fix), Map.has_key?(point, key), do: {key, point[key]})
      )
    end
  end

  defp points(_none), do: nil

  @spec index([map]) :: Jason.OrderedObject.t()
  def index(entries) do
    versions = Enum.flat_map(entries, &(get(&1, :versions) || []))
    approvals = Enum.flat_map(versions, &(get(&1, :approvals) || []))

    context = %{
      names: names(Enum.map(versions ++ approvals, &get(&1, :user_id))),
      runs: run_ids(Enum.map(versions, &get(&1, :run_id)))
    }

    object([
      {"version", @wire_version},
      {"artifacts", Enum.map(entries, &artifact(&1, context))}
    ])
  end

  defp artifact(entry, context) do
    object([
      {"type", get(entry, :type)},
      {"name", get(entry, :name)},
      {"stage_id", get(entry, :stage_id)},
      {"approved_version", get(entry, :run_version)},
      {"newest_version", newest_number(get(entry, :versions) || [])},
      {"changed_after_approval", get(entry, :changed_after_approval) == true},
      {"versions", Enum.map(get(entry, :versions) || [], &index_version(&1, context))}
    ])
  end

  # The newest version that no run a member cancelled wrote.
  defp newest_number(versions) do
    versions
    |> Enum.reject(&(get(&1, :cancelled) == true))
    |> Enum.map(&get(&1, :number))
    |> Enum.filter(&is_integer/1)
    |> Enum.max(fn -> nil end)
  end

  defp index_version(version, context) do
    object([
      {"id", version_id(version)},
      {"number", get(version, :number)},
      {"writer", writer(version, context)},
      {"cancelled", get(version, :cancelled) == true},
      {"withdrawn", get(version, :withdrawn) == true},
      {"stage_id", get(version, :stage_id)},
      {"note", get(version, :note)},
      {"decision", get(version, :decision)},
      {"decision_at", time(get(version, :decision_at))},
      {"at", time(get(version, :inserted_at))},
      {"files", Enum.map(get(version, :files) || [], &file/1)},
      {"approvals", Enum.map(get(version, :approvals) || [], &approval(&1, context))}
    ])
  end

  # A version written by a run has the run's id, `run_id` of the answer to the redemption
  # of the run code (`Apiary.Contract.Enrolment.run_answer_body/1`), and the run's
  # `target_version` where it has one; one written by a person has the person's name.
  defp writer(version, context) do
    case text(get(version, :writer)) do
      "run" ->
        run = Map.get(context.runs, get(version, :run_id), %{})

        object(
          [
            {"kind", "run"},
            {"run_id", run[:run_id]},
            {"workflow", get(version, :workflow)}
          ] ++ if(run[:target_version], do: [{"target_version", run.target_version}], else: [])
        )

      "person" ->
        object([{"kind", "person"}, {"name", name(context, get(version, :user_id))}])

      _other ->
        nil
    end
  end

  defp file(file) do
    object([
      {"filename", get(file, :filename)},
      {"content_type", get(file, :content_type)},
      {"size", get(file, :size)},
      {"sha256", get(file, :sha256)}
    ])
  end

  # An approval that a gate `none` recorded with no member has no person: `by` null and
  # `automatic` true.
  defp approval(approval, context) do
    automatic = get(approval, :automatic) == true

    object([
      {"by",
       if(automatic, do: nil, else: object([{"name", name(context, get(approval, :user_id))}]))},
      {"automatic", automatic},
      {"stage_id", get(approval, :stage_id)},
      {"at", time(get(approval, :inserted_at))}
    ])
  end

  # notes/1 is the open notes of the work item (`Apiary.Stages.notes/1`), oldest first: a
  # request for changes, an escalation resolved with a note or accepted (`resolution`
  # "accepted", with its note or null), a move, what a member gave
  # Explore (an answer, a review comment or a reply) and the gaps of failed checks that
  # started a round. `id` is the public id of the first three (`gd_…`, `es_…`), of an
  # answer to a question (`an_…`) and of the comment of Run another round that is not
  # an escalation's note (`rc_…`), which a run sends as `decision` in a push; null for the
  # others. A request for changes, a move and an escalation have `criteria`, the ids of
  # the acceptance criteria the note changes, in the order of the criteria, [] for none
  # and once the ticks are spent (`Apiary.Stages.notes/1`); the other kinds have no
  # `criteria`.
  @spec notes([map]) :: [Jason.OrderedObject.t()]
  def notes(notes) do
    context = %{names: names(Enum.map(notes, &get(&1, :user_id)))}

    for note <- notes do
      object(
        [
          {"id", get(note, :id)},
          {"kind", text(get(note, :kind))},
          {"stage_id", get(note, :stage_id)},
          {"by", by(note, context)},
          {"note", get(note, :note)}
        ] ++
          resolution(note) ++
          criteria(note) ++
          [
            {"artifact_version_id", get(note, :artifact_version_id)},
            {"at", time(get(note, :inserted_at))}
          ]
      )
    end
  end

  @criteria_kinds ~w(request_changes move escalation)

  # An escalation that a member accepted has `resolution` "accepted"; no other note has it.
  defp resolution(note) do
    if get(note, :resolution) in [:accept, "accept"],
      do: [{"resolution", "accepted"}],
      else: []
  end

  # The criteria of a note of a kind that has them (`notes/1`).
  defp criteria(note) do
    if text(get(note, :kind)) in @criteria_kinds,
      do: [{"criteria", get(note, :criteria) || []}],
      else: []
  end

  # A failed check has no person.
  defp by(note, context) do
    if text(get(note, :kind)) == "check",
      do: nil,
      else: object([{"name", name(context, get(note, :user_id))}])
  end

  # The name of each person, read once per id (`Apiary.Dispatches.Inputs.person_name/1`).
  defp names(user_ids) do
    user_ids
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
    |> Map.new(&{&1, Inputs.person_name(&1)})
  end

  defp name(context, user_id), do: Map.get(context.names, user_id, Inputs.former_member())

  # The run id of each run of the queue, as the answer to the redemption of the run code
  # has it, and the run's target version, `target_version` of its harness walk
  # (`Apiary.Harnesses.RunHarness`), which the run's documents have: nil for a run with no
  # walk, queued before walks were kept, and for a walk that read no target. Each by the
  # row's id, which `Apiary.Artifacts` keeps on a version.
  defp run_ids(ids) do
    case ids |> Enum.filter(&is_binary/1) |> Enum.uniq() do
      [] ->
        %{}

      ids ->
        Repo.all(
          from d in DispatchRun,
            left_join: h in RunHarness,
            on: h.dispatch_run_id == d.id,
            where: d.id in ^ids,
            select: {d.id, %{run_id: d.run_id, target_version: h.target_version}}
        )
        |> Map.new()
    end
  end

  @spec next_session({:session, map} | :end) :: Jason.OrderedObject.t()
  def next_session(:end), do: Jason.OrderedObject.new([{"next", "end"}])

  def next_session({:session, next}) do
    members =
      for key <-
            ~w(session workflow model_choice model_provider_credential_name time_limit_minutes
                    type_settings inputs)a,
          (value = Map.fetch!(next, key)) != nil,
          do: {Atom.to_string(key), value}

    Jason.OrderedObject.new([{"next", "session"} | members])
  end

  @spec version(map, String.t(), String.t()) :: Jason.OrderedObject.t()
  def version(version, type, name) do
    object([
      {"version", @wire_version},
      {"artifact",
       object([
         {"type", type},
         {"name", name},
         {"version", ref(version)}
       ])}
    ])
  end

  defp ref(nil), do: nil

  defp ref(version) when is_map(version),
    do: object([{"id", version_id(version)}, {"number", get(version, :number)}])

  defp ref(_version), do: nil

  # A version's public id (`av_...`): `public_id` of `Apiary.Artifacts.Version`, or `id`
  # of the maps `Apiary.Stages` returns.
  defp version_id(version), do: get(version, :public_id) || get(version, :id)

  # A field of a map or a struct by its atom key, or by its name where the map is keyed
  # by strings.
  defp get(nil, _key), do: nil

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp get(_value, _key), do: nil

  defp text(nil), do: nil
  defp text(value) when is_atom(value), do: Atom.to_string(value)
  defp text(value) when is_binary(value), do: value
  defp text(_value), do: nil

  defp time(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp time(%NaiveDateTime{} = at),
    do: at |> DateTime.from_naive!("Etc/UTC") |> time()

  defp time(_value), do: nil

  @spec findings([map], [map], %{String.t() => String.t()}) :: Jason.OrderedObject.t()
  def findings(findings, bases, names) do
    object([
      {"bases",
       Enum.map(
         bases,
         &object([{"target", Apiary.Runs.Target.document(&1.target)}, {"base", &1.base}])
       )},
      {"findings", Enum.map(findings, &finding(&1, names))}
    ])
  end

  defp finding(finding, names) do
    object([
      {"id", Apiary.Findings.Finding.id(finding)},
      {"target", Apiary.Runs.Target.document(finding.target)},
      {"stage", stage_name(names, finding.stage_id)},
      {"source", object([{"kind", finding.source_kind}, {"name", finding.source_name}])},
      {"severity", finding.severity},
      {"place",
       object(
         for key <- ~w(quote file line version),
             Map.has_key?(finding.place, key),
             do: {key, finding.place[key]}
       )},
      {"point", finding.point},
      {"problem", finding.problem},
      {"fix", finding.fix},
      {"proof", finding.proof},
      {"state", finding.state},
      {"disputed", finding.disputed},
      {"events", Enum.map(finding.events, &finding_event(&1, names))}
    ])
  end

  defp finding_event(event, names) do
    actor =
      case event.actor_kind do
        "qory" -> object([{"kind", "qory"}, {"name", event.actor_name}])
        "person" -> object([{"kind", "person"}])
      end

    object(
      [
        {"kind", event.kind},
        {"round", event.round},
        {"stage", stage_name(names, event.stage_id)},
        {"actor", actor}
      ] ++
        for(
          {key, value} <- [{"version", event.version}, {"reason", event.reason}],
          value,
          do: {key, value}
        )
    )
  end

  @spec findings_posted(
          [{String.t(), String.t()}],
          [{String.t(), non_neg_integer}],
          %{String.t() => String.t()}
        ) :: Jason.OrderedObject.t()
  def findings_posted(created, open_blocking, names) do
    object([
      {"created", Enum.map(created, fn {ref, id} -> object([{"ref", ref}, {"id", id}]) end)},
      {"open_blocking",
       Enum.map(open_blocking, fn {stage_id, count} ->
         object([{"stage", stage_name(names, stage_id)}, {"count", count}])
       end)}
    ])
  end

  defp stage_name(names, "st_" <> rest = stage_id), do: Map.get(names, stage_id, rest)
  defp stage_name(names, stage_id), do: Map.get(names, stage_id, stage_id)

  defp object(pairs), do: Jason.OrderedObject.new(pairs)
end

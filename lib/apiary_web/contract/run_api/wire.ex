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
  #   its outputs with each check result, the newest verdict with its points, each
  #   workflow's newest verdict without its points, the stage's gaps (why it waits for a
  #   workflow, or the failed checks that started its round), the work item's notes, then a
  #   note for each open event of its change requests (`event_notes/2`), the commits its
  #   earlier runs pushed (`pushed_commits`), and its open change requests with their checks
  #   (`change_requests`), last, as a list of checks can be long.
  # - `index/1`: every artifact of the work item with its versions, each version's files,
  #   writer, approvals (by a person, or `automatic`), whether it does
  #   not count (`Apiary.Artifacts.cancelled?/1`), whether it is a withdrawal, and the
  #   person's note that asked for it with the note's time (`Apiary.Stages.artifact_index/1`).
  # - `version/3`: a version as a push returns it.
  # - `findings/2`: the findings of the run's work item on the run's target and the bases
  #   of the run's folders (`Apiary.Findings.list/3`, `Apiary.Findings.bases/2`), as the run
  #   contract's `findings.schema.json` has them, with each stage by its id. The actor of
  #   a person's event has no
  #   name. A base of a folder other than "." has its `name`, and `must_understand` lists
  #   `/bases/N/name` for it.
  # - `findings_posted/2`: the answer to a batch of findings events: the id of each raise by
  #   its ref, and the count of open blocking findings of each stage that owns a finding
  #   (`findings-post-answer.schema.json`).
  # - `next_session/1`: the result of a next-session request
  #   (`Apiary.Stages.next_session/2`): `next`, then, for a next session, `session`,
  #   `workflow`, `model_choice`, `model_provider_credential_name`, `time_limit_minutes`,
  #   `type_settings` and `inputs`, each member that is nil left out, and `base_held` and
  #   `session_access`, with `must_understand` listing each, for an answer that has them.
  #
  # A person is written by name, as Explore's input writes a person
  # (`Apiary.Dispatches.Inputs.person_name/1`); a run by its run id.

  import Ecto.Query, only: [from: 2]

  alias Apiary.Repo
  alias Apiary.Dispatches.{DispatchRun, Inputs}
  alias Apiary.Facts.MemberStart
  alias Apiary.Findings
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Lingo.Domain
  alias Apiary.Runs.Run
  alias ApiaryWeb.Contract.RunApi.Boundary

  @wire_version 1

  # The members of Explore's input that the work item's answer takes, in this order.
  @from_explore ~w(ticket instruction comments comments_omitted)

  @spec work_item(map, [{map, map | nil}]) ::
          {:ok, Jason.OrderedObject.t()} | {:error, :ticket_gone | :inputs_invalid}
  def work_item(%{run: run, dispatch_run: dispatch_run, work_item: work_item}, verdicts) do
    explore =
      Inputs.explore(
        work_item,
        dispatch_run,
        %{
          domain: Domain.name(work_item.workspace),
          target: nil,
          destinations: Apiary.Targets.destinations(work_item.workspace_id)
        },
        Inputs.max_bytes()
      )

    with {:ok, inputs} <- explore do
      status = Boundary.status(work_item, dispatch_run)
      stage_id = stage_value(get(status, :stage), :id)
      # The process document of the run's version, read once for the stage's slug and
      # lock; nil for a work item in no stage.
      document = if stage_id, do: Boundary.process_document(work_item, dispatch_run)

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
              {"round", Boundary.round(dispatch_run)},
              {"can_return", Boundary.can_return?(work_item, dispatch_run)}
            ])},
           {"stage", stage(status, document, Boundary.stage_id(dispatch_run))},
           {"inputs", Enum.map(Boundary.inputs(work_item, dispatch_run) || [], &input/1)},
           {"outputs", Enum.map(get(status, :outputs) || [], &output/1)},
           {"verdict", verdict(List.first(verdicts))},
           {"verdicts", workflow_verdicts(verdicts)},
           {"gaps", get(status, :gaps)}
         ] ++
           Enum.filter(inputs.values, fn {key, _value} -> key in @from_explore end) ++
           [
             {"notes",
              notes(Boundary.notes(work_item, dispatch_run)) ++
                event_notes(Boundary.open_facts(work_item, dispatch_run), dispatch_run)},
             {"pushed_commits", pushed_commits(Boundary.pushed_commits(work_item, run))},
             {"change_requests",
              Enum.map(Boundary.change_requests(work_item, dispatch_run), &change_request/1)}
           ]
       )}
    else
      {:error, {:inputs_invalid, _input, _rule}} -> {:error, :inputs_invalid}
      {:error, :ticket_gone} -> {:error, :ticket_gone}
    end
  end

  # The stage of `status` (`Apiary.Stages.status/4`), read in the process document
  # `document`; `placed` is the id for a work item whose status names no stage.
  @spec stage(map | nil, map | nil, String.t() | nil) :: Jason.OrderedObject.t()
  def stage(status, document, placed \\ nil) do
    stage = get(status, :stage)
    stage_id = stage_value(stage, :id)

    object([
      {"id", stage_id || placed},
      {"name", stage_value(stage, :name)},
      {"slug", slug(document, stage_id)},
      {"round", get(status, :round)},
      {"rounds", get(status, :rounds)},
      {"state", text(get(status, :state))},
      {"criteria_locked", Boundary.criteria_locked?(document, stage_id)}
    ])
  end

  # The commits the work item's earlier runs reported pushing, in the order of the run's
  # number and then the order the run reported them, each with the collection of the
  # reporting run's target; `[]` for none.
  @spec pushed_commits([map]) :: [Jason.OrderedObject.t()]
  def pushed_commits(entries) do
    Enum.map(entries, fn entry ->
      object([
        {"collection", entry.collection},
        {"write_path", entry.write_path},
        {"system", entry.system},
        {"path", entry.path},
        {"commit", entry.commit},
        {"run_id", entry.run_id},
        {"cancelled", entry.cancelled},
        {"at", time(entry.at)}
      ])
    end)
  end

  # The name of the work item's stage in the work item's process document, in lower case
  # with hyphens (`Apiary.Findings.stage_name/2`); nil for a work item in no stage.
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

  # verdict/1 is the newest verdict as the work item's answer has it: its value, its
  # points (`{text, action, question?, fix?}`, nil for none) and its version, or nil for
  # none. `workflow` is the workflow whose session pushed the version, `draft_version`
  # the version of the change request that the session worked on, and `stage` the stage
  # of the version; a version without one has no such member.
  defp verdict(nil), do: nil

  defp verdict({version, content}) do
    object(
      [
        {"verdict", content["verdict"]},
        {"points", points(content["points"])},
        {"version", ref(version)}
      ] ++ verdict_origin(version)
    )
  end

  # The verdicts that have a workflow, each without its points.
  defp workflow_verdicts(verdicts) do
    for {version, content} <- verdicts, get(version, :workflow) do
      object(
        [{"verdict", content["verdict"]}, {"version", ref(version)}] ++ verdict_origin(version)
      )
    end
  end

  defp verdict_origin(version) do
    present("workflow", get(version, :workflow)) ++
      present("draft_version", get(version, :draft_version)) ++
      present("stage", get(version, :stage_id))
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

    verdicts =
      for entry <- entries, get(entry, :type) == "verdict", do: get(entry, :versions) || []

    context = %{
      names: names(Enum.map(versions ++ approvals, &get(&1, :user_id))),
      runs: run_ids(Enum.map(versions, &get(&1, :run_id))),
      # A run of a process's start stores its versions in the work item's stage, but its
      # verdict is of the stage of its process.
      stages:
        for(version <- Enum.concat(verdicts), id = get(version, :run_id), uniq: true, do: id)
        |> Boundary.verdict_stages()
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
      {"versions",
       Enum.map(get(entry, :versions) || [], &index_version(&1, get(entry, :type), context))}
    ])
  end

  # The newest version that counts (`cancelled` false).
  defp newest_number(versions) do
    versions
    |> Enum.reject(&(get(&1, :cancelled) == true))
    |> Enum.map(&get(&1, :number))
    |> Enum.filter(&is_integer/1)
    |> Enum.max(fn -> nil end)
  end

  defp index_version(version, type, context) do
    stage_id = get(version, :stage_id)

    object([
      {"id", version_id(version)},
      {"number", get(version, :number)},
      {"writer", writer(version, context)},
      {"cancelled", get(version, :cancelled) == true},
      {"withdrawn", get(version, :withdrawn) == true},
      {"stage_id",
       if(type == "verdict",
         do: Map.get(context.stages, get(version, :run_id), stage_id),
         else: stage_id
       )},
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
  # `target_version` where it has one; one written by a person has the person's name, and
  # one that Qory Apiary wrote itself has its kind alone.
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

      "apiary" ->
        object([{"kind", "apiary"}])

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

  # An approval that a gate `none`, or the change requests of a person's gate, recorded
  # with no member has no person: `by` null and `automatic` true.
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

  # notes/1 is the open notes of the work item (`Apiary.Stages.run_notes/1`), oldest first: a
  # request for changes, an escalation resolved with a note or accepted (`resolution`
  # "accepted", with its note or null), a move, what a member gave
  # Explore (an answer, a review comment or a reply) and the gaps of failed checks that
  # started a round. `id` is the public id of the first three (`gd_…`, `es_…`), of an
  # answer to a question (`an_…`) and of the comment of Run another round that is not
  # an escalation's note, or of one sent with a round or with a request for changes
  # (`rc_…`), which a run sends as `decision` in a push; null for the
  # others. A work item taken in from a change request also has what the person who took it
  # in wrote (`take_in`) and the comment it was taken in for (`comment`); a comment from
  # outside on the work item's change requests is a `comment` too. A `comment`'s `by` is
  # its author in the other system, its `at` when Qory Apiary stored it, and it alone has
  # `acted_by`, the member who sent it to the run, null for none. A request for changes, a
  # move and an escalation have `criteria`, the ids of the acceptance criteria the note changes, in the order of the criteria, [] for none
  # and once the ticks are spent (`Apiary.Stages.notes/1`); the other kinds have no
  # `criteria`. A review comment and a reply to one have `comment`, the comment's id in the
  # review comments, and `on`, what the comment is on as the review comments have it; no
  # other note has them: an escalation that comments resolved has no note, and each comment
  # is a note of kind `answer`.
  @spec notes([map]) :: [Jason.OrderedObject.t()]
  def notes(notes) do
    context = %{
      names: names(Enum.flat_map(notes, &[get(&1, :user_id), get(&1, :acted_by_id)]))
    }

    for note <- notes do
      object(
        [
          {"id", get(note, :id)},
          {"kind", text(get(note, :kind))},
          {"stage_id", get(note, :stage_id)},
          {"by", by(note, context)}
        ] ++
          acted_by(note, context) ++
          [{"note", get(note, :note)}] ++
          resolution(note) ++
          criteria(note) ++
          [
            {"artifact_version_id", get(note, :artifact_version_id)},
            {"at", time(get(note, :at) || get(note, :inserted_at))}
          ] ++ commented(note)
      )
    end
  end

  defp commented(%{comment_id: id, on: %{} = on}) when is_binary(id),
    do: [{"comment", id}, {"on", on}]

  defp commented(_note), do: []

  @event_kinds ~w(change.conflicted change.out_of_date change.checks_failed)

  # event_notes/2 is one note of kind `event` for each of `facts`, the open records of the
  # work item's change requests and of the one the run names (`Boundary.open_facts/2`),
  # that is of one of the three kinds about the change or of a kind that a process that
  # starts besides at take in names, once for a record that several processes name. A
  # start (`Apiary.Facts.MemberStart`) is no event and has no note.
  # No person wrote the note, so `id` and `by` are null. `note` is the adapter's line,
  # `at` the event's time and `event.label` the label of the kind at the adapter, null
  # where the adapter lists no such kind.
  #
  # `event.failed_checks` is the failed checks that the adapter sent with the event, each
  # with its `name` and, where it has one, its `log`. Only the runs of a process that
  # starts on the event get them, its first run and each later one: the process of
  # `dispatch_run` (`Boundary.run_process/1`) is the entry of a fact of the record. The
  # member is left out in every run of another process and where the event had none.
  @spec event_notes([map], DispatchRun.t()) :: [Jason.OrderedObject.t()]
  def event_notes(facts, dispatch_run) do
    failed_checks = facts |> of_process(dispatch_run) |> Boundary.failed_checks()

    for fact <- Enum.uniq_by(facts, & &1.id),
        fact.kind not in MemberStart.kinds(),
        fact.kind in @event_kinds or fact.entry != nil do
      object([
        {"id", nil},
        {"kind", "event"},
        {"stage_id", nil},
        {"by", nil},
        {"note", fact.summary},
        {"at", time(fact.reported_at)},
        {"event",
         object(
           [{"kind", fact.kind}, {"key", fact.key}, {"label", fact.label}] ++
             failed_checks(failed_checks[fact.id])
         )}
      ])
    end
  end

  # The ids of the records of failed checks in `facts` that start the process of the run.
  # The process is read only where a fact has one, as the read takes queries.
  defp of_process(facts, dispatch_run) do
    case for %{kind: "change.checks_failed", entry_id: id} = fact when id != nil <- facts,
             do: fact do
      [] ->
        []

      started ->
        process = Boundary.run_process(dispatch_run)
        for fact <- started, fact.entry_id == process, do: fact.id
    end
  end

  defp failed_checks(nil), do: []

  defp failed_checks(checks) do
    [
      {"failed_checks",
       for check <- checks do
         object(
           for member <- ~w(name log), is_map_key(check, member), do: {member, check[member]}
         )
       end}
    ]
  end

  # An open change request with its checks (`Apiary.Facts.Reader.change_requests/2`).
  defp change_request(%{checks: checks} = change_request) do
    object([
      {"collection", change_request.collection},
      {"ref", change_request.ref},
      {"checks",
       object([
         {"version", checks.version},
         {"state", checks.state},
         {"items",
          for(item <- checks.items, do: object([{"name", item.name}, {"state", item.state}]))}
       ])}
    ])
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

  # The member of Qory Apiary who sent a comment from outside to the run, as `by/2` names a
  # person, null for none (`notes/1`); no other note has it.
  defp acted_by(note, context) do
    if text(get(note, :kind)) == "comment" do
      id = get(note, :acted_by_id)
      [{"acted_by", id && object([{"name", name(context, id)}])}]
    else
      []
    end
  end

  # A failed check has no person, and a comment's author is not a person of Qory Apiary.
  defp by(note, context) do
    case text(get(note, :kind)) do
      "check" -> nil
      "comment" -> object([{"name", get(note, :author)}])
      _kind -> object([{"name", name(context, get(note, :user_id))}])
    end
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

  # What a session on a machine has and the session of a run that a member has does not: it
  # runs on the member's program and model, with no time limit.
  @machine_only ~w(model_choice model_provider_credential_name time_limit_minutes)a

  # The answer to a next-session request, of `run` when given.
  @spec next_session({:session, map} | :end, Run.t() | nil) :: Jason.OrderedObject.t()
  def next_session(next, run \\ nil)

  def next_session(:end, _run), do: Jason.OrderedObject.new([{"next", "end"}])

  def next_session({:session, next}, run) do
    left_out = if run && Run.member?(run), do: @machine_only, else: []

    members =
      for key <-
            ~w(session workflow model_choice model_provider_credential_name time_limit_minutes
                    type_settings inputs)a,
          key not in left_out,
          (value = Map.fetch!(next, key)) != nil,
          do: {Atom.to_string(key), value}

    known =
      for key <- ~w(base_held session_access)a,
          value = next[key],
          do: {Atom.to_string(key), value}

    must =
      if known == [],
        do: [],
        else: [{"must_understand", for({name, _value} <- known, do: "/" <> name)}]

    Jason.OrderedObject.new([{"next", "session"} | members ++ known ++ must])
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

  @spec findings([map], [map]) :: Jason.OrderedObject.t()
  def findings(findings, bases) do
    named = for {%{name: name}, index} <- Enum.with_index(bases), name != ".", do: index

    object(
      [
        {"bases", Enum.map(bases, &base/1)},
        {"findings", Enum.map(findings, &finding/1)}
      ] ++
        if(named == [],
          do: [],
          else: [{"must_understand", Enum.map(named, &"/bases/#{&1}/name")}]
        )
    )
  end

  defp base(%{name: "."} = base),
    do: object([{"target", Apiary.Runs.Target.document(base.target)}, {"base", base.base}])

  defp base(base) do
    object([
      {"target", Apiary.Runs.Target.document(base.target)},
      {"name", base.name},
      {"base", base.base}
    ])
  end

  @doc false
  # finding/1 is a finding in the form of the findings of a run (`findings/2`).
  @spec finding(Apiary.Findings.Finding.t()) :: Jason.OrderedObject.t()
  def finding(finding) do
    object([
      {"id", Apiary.Findings.Finding.id(finding)},
      {"target", Apiary.Runs.Target.document(finding.target)},
      {"stage", finding.stage_id},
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
      {"events", Enum.map(finding.events, &finding_event/1)}
    ])
  end

  defp finding_event(event) do
    actor =
      case event.actor_kind do
        "qory" -> object([{"kind", "qory"}, {"name", event.actor_name}])
        "person" -> object([{"kind", "person"}])
      end

    object(
      [
        {"kind", event.kind},
        {"round", event.round},
        {"stage", event.stage_id},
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
          [{String.t(), non_neg_integer}]
        ) :: Jason.OrderedObject.t()
  def findings_posted(created, open_blocking) do
    object([
      {"created", Enum.map(created, fn {ref, id} -> object([{"ref", ref}, {"id", id}]) end)},
      {"open_blocking",
       Enum.map(open_blocking, fn {stage_id, count} ->
         object([{"stage", stage_id}, {"count", count}])
       end)}
    ])
  end

  defp object(pairs), do: Jason.OrderedObject.new(pairs)
end

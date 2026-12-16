defmodule ApiaryWeb.StagesLive.Draft do
  # The process document as the Workflows page edits it before a save: pure functions over
  # the document's map, with string keys as the schema has them. Every change keeps the
  # fields it does not touch, unknown fields included (the spec's § The process
  # document). A stage's id is made once, when the stage is added, and never changes; so
  # is a process's.
  #
  # The page edits a `qory.process/v2` document: a stored `qory.process/v1` document is read
  # as one first (`as_v2/4`), and a save stores v2. The canvas's column of stage cards is
  # the stages of the process that starts at take in (`stages/1`). The other processes are
  # lanes, edited whole (`add_process/3`, `reorder_processes/2`, `move_process/3`,
  # `apply_process_form/4`); their order is their rank.
  @moduledoc false

  alias Apiary.Processes
  alias Apiary.Stages.Runner

  @rounds 2

  # A process's round limit where it sets none (the process schema's default).
  @round_limit 2

  # The value of the "Starts" choice for `feedback: new`, which no event kind can have.
  @feedback "@feedback"

  @doc false
  def feedback, do: @feedback

  @doc false
  def round_limit, do: @round_limit

  @doc false
  # The stages of the canvas's column: the take-in process's (the moduledoc).
  def stages(doc), do: (Processes.take_in_process(doc) || %{})["stages"] || []

  # The place of the take-in process among `processes` (`Apiary.Processes.processes/1`),
  # the first where none starts at take in.
  defp column(processes), do: Enum.find_index(processes, &Processes.take_in?/1) || 0

  defp put_stages(doc, stages) do
    processes = Processes.processes(doc)

    %{
      doc
      | "processes" =>
          List.update_at(processes, column(processes), &Map.put(&1, "stages", stages))
    }
  end

  @doc false
  # as_v2/2 is `doc` as a `qory.process/v2` document; a v2 document is unchanged. A v1
  # document of `owner`, the id of a workspace or of a workspace type's version, becomes
  # one process named Deliver, with the id `Apiary.Processes.process_id(owner)` and its
  # stages as they are, which starts at take in. Deliver may start at each stage but its
  # first that has a workflow, the first of them offered first, as a v1 document may.
  def as_v2(%{"schema" => "qory.process/v2"} = doc, _owner), do: doc

  def as_v2(%{"stages" => stages} = doc, owner) when is_binary(owner) do
    process =
      put_start_stage(
        %{
          "id" => Processes.process_id(owner),
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => stages
        },
        stages
      )

    %{"schema" => "qory.process/v2", "processes" => [process]}
    |> put_some("machine", doc["machine"])
    |> put_some("tracks", doc["tracks"])
  end

  defp put_start_stage(process, [_first | rest]) do
    case for(stage <- rest, Runner.workflows(stage) != [], do: stage["id"]) do
      [] ->
        process

      [default | _rest] = from ->
        Map.put(process, "start_stage", %{"from" => from, "default" => default})
    end
  end

  defp put_start_stage(process, []), do: process

  defp put_some(map, _key, nil), do: map
  defp put_some(map, key, value), do: Map.put(map, key, value)

  # A new stage named `name` at place `at` (0 is first), the end for nil or a place past it.
  @doc false
  def add_stage(doc, name, at \\ nil) do
    stage = %{
      "id" => Processes.new_stage_id(),
      "name" => name,
      "inputs" => [],
      "sequence" => [],
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }

    stages = stages(doc)
    at = if is_integer(at) and at >= 0, do: min(at, length(stages)), else: length(stages)
    {put_stages(doc, List.insert_at(stages, at, stage)), stage["id"]}
  end

  @doc false
  def remove_stage(doc, id),
    do: put_stages(doc, Enum.reject(stages(doc), &(&1["id"] == id)))

  # Moves the stage `by` places, within the line.
  @doc false
  def move(doc, id, by) do
    stages = stages(doc)

    case Enum.find_index(stages, &(&1["id"] == id)) do
      nil ->
        doc

      from ->
        to = min(max(from + by, 0), length(stages) - 1)
        {stage, rest} = List.pop_at(stages, from)
        put_stages(doc, List.insert_at(rest, to, stage))
    end
  end

  # The stages in the order of `ids`, when `ids` is the same set of stages; else unchanged.
  @doc false
  def reorder(doc, ids) when is_list(ids) do
    by_id = Map.new(stages(doc), &{&1["id"], &1})

    if Enum.sort(ids) == Enum.sort(Map.keys(by_id)) and length(ids) == map_size(by_id),
      do: put_stages(doc, Enum.map(ids, &Map.fetch!(by_id, &1))),
      else: doc
  end

  def reorder(doc, _ids), do: doc

  @doc false
  # The stage `id` changed by `fun`, in whichever process has it.
  def update_stage(doc, id, fun) do
    change = fn stages -> Enum.map(stages, &if(&1["id"] == id, do: fun.(&1), else: &1)) end

    %{
      doc
      | "processes" => Enum.map(Processes.processes(doc), &Map.update(&1, "stages", [], change))
    }
  end

  ## Processes, the lanes of a v2 document

  @doc false
  # The process `id`; nil for none.
  def process(doc, id) when is_binary(id),
    do: Enum.find(Processes.processes(doc), &(&1["id"] == id))

  def process(_doc, _id), do: nil

  @doc false
  # add_process/3 is the document with a new process last, and its id: one stage, which
  # runs `workflow` (none for nil) and has no gate, named `name`, and the process too. It
  # starts only from the … menu until its start is changed.
  def add_process(doc, workflow, name) do
    process = %{
      "id" => Processes.new_process_id(),
      "name" => name,
      "start" => %{"member" => true},
      "stages" => [
        %{
          "id" => Processes.new_stage_id(),
          "name" => name,
          "inputs" => [],
          "sequence" => if(workflow, do: [%{"workflow" => workflow}], else: []),
          "outputs" => [],
          "gate" => %{"kind" => "none"}
        }
      ]
    }

    {%{doc | "processes" => Processes.processes(doc) ++ [process]}, process["id"]}
  end

  @doc false
  # The processes in the order of `ids`, their rank, when `ids` is the same set of
  # processes; else unchanged.
  def reorder_processes(doc, ids) when is_list(ids) do
    by_id = Map.new(Processes.processes(doc), &{&1["id"], &1})

    if Enum.sort(ids) == Enum.sort(Map.keys(by_id)) and length(ids) == map_size(by_id),
      do: %{doc | "processes" => Enum.map(ids, &Map.fetch!(by_id, &1))},
      else: doc
  end

  def reorder_processes(doc, _ids), do: doc

  @doc false
  # Moves the process `id` `by` places in the rank.
  def move_process(doc, id, by) do
    case Enum.find_index(Processes.processes(doc), &(&1["id"] == id)) do
      from when is_integer(from) ->
        processes = Processes.processes(doc)
        to = min(max(from + by, 0), length(processes) - 1)
        {process, rest} = List.pop_at(processes, from)
        %{doc | "processes" => List.insert_at(rest, to, process)}

      _none ->
        doc
    end
  end

  @doc false
  # apply_process_form/4 is the v2 document with the process `id` changed by the panel's
  # `params`: `"when"`, an event kind, `feedback/0` or "" for neither; `"member"`, "true"
  # for the … menu; `"workflow"`, the workflow of its one step, "" for none, with `names`
  # the name each workflow shows: a process named as its workflow was, and its stage, take
  # the new workflow's name; `"round_limit"`, 1 to 10. `{:ok, doc}`, or `{:error,
  # :round_limit}` for a round limit that is no number from 1 to 10, which leaves the
  # other values out too. Values the params do not have stay.
  def apply_process_form(doc, id, params, names) do
    with %{} = process <- process(doc, id),
         {:ok, limit} <- process_limit(params["round_limit"], process) do
      changed =
        process
        |> put_start(params)
        |> put_step(params["workflow"], names)
        |> put_or_drop("round_limit", limit)

      {:ok,
       %{
         doc
         | "processes" =>
             Enum.map(Processes.processes(doc), &if(&1["id"] == id, do: changed, else: &1))
       }}
    else
      nil -> {:ok, doc}
      :error -> {:error, :round_limit}
    end
  end

  defp process_limit(nil, process), do: {:ok, process["round_limit"]}

  # A limit equal to the process's, the default included, keeps the process as it is.
  defp process_limit(text, process) when is_binary(text) do
    case Integer.parse(String.trim(text)) do
      {n, ""} when n in 1..10 ->
        if n == (process["round_limit"] || @round_limit),
          do: {:ok, process["round_limit"]},
          else: {:ok, n}

      _other ->
        :error
    end
  end

  defp process_limit(_value, _process), do: :error

  # The process's start with the panel's "Starts" and "From the … menu"; `take_in` and
  # `when` stay. A start with no key left goes.
  defp put_start(process, params) do
    start = process["start"] || %{}

    start =
      case params["when"] do
        nil -> start
        "" -> Map.drop(start, ["event", "feedback"])
        @feedback -> start |> Map.delete("event") |> Map.put("feedback", "new")
        kind when is_binary(kind) -> start |> Map.delete("feedback") |> Map.put("event", kind)
      end

    start =
      case params["member"] do
        nil -> start
        "true" -> Map.put(start, "member", true)
        _off -> Map.delete(start, "member")
      end

    if start == %{}, do: Map.delete(process, "start"), else: Map.put(process, "start", start)
  end

  # The workflow of a process's one step (`step_workflow/1`), "" for none; the step's
  # other fields stay. A process named as its old workflow shows, and its stage of the
  # same name, take the new workflow's name.
  defp put_step(%{"stages" => [stage]} = process, workflow, names) when is_binary(workflow) do
    with {:ok, old} <- step_workflow(process),
         true <- workflow == "" or workflow_name?(workflow) do
      new = if workflow != "", do: workflow
      entry = List.first(stage["sequence"] || []) || %{}
      stage = Map.put(stage, "sequence", if(new, do: [Map.put(entry, "workflow", new)], else: []))
      name = process["name"]

      if new && old && name == Apiary.Stages.workflow_name(names, old) do
        new_name = Apiary.Stages.workflow_name(names, new)
        stage = if stage["name"] == name, do: Map.put(stage, "name", new_name), else: stage
        %{process | "stages" => [stage]} |> Map.put("name", new_name)
      else
        %{process | "stages" => [stage]}
      end
    else
      _other -> process
    end
  end

  defp put_step(process, _workflow, _names), do: process

  @doc false
  # The workflow of a process's one step, `{:ok, name}`, `{:ok, nil}` for a step with no
  # workflow; `:error` for a process with more than one stage, or a stage that runs more
  # than one workflow or a loop.
  def step_workflow(%{"stages" => [stage]}) do
    case stage["sequence"] || [] do
      [] -> {:ok, nil}
      [%{"workflow" => workflow}] when is_binary(workflow) -> {:ok, workflow}
      _other -> :error
    end
  end

  def step_workflow(_process), do: :error

  defp put_or_drop(map, key, nil), do: Map.delete(map, key)
  defp put_or_drop(map, key, value), do: Map.put(map, key, value)

  @doc false
  def put_machine(doc, machine) do
    case String.trim(machine || "") do
      "" -> doc
      value -> Map.put(doc, "machine", value)
    end
  end

  ## The sequence

  # A workflow entry at the end of the sequence, or of the loop at `loop`.
  @doc false
  def add_entry(stage, workflow, nil),
    do: %{stage | "sequence" => stage["sequence"] ++ [%{"workflow" => workflow}]}

  def add_entry(stage, workflow, loop) do
    update_loop(stage, loop, fn l -> %{l | "body" => l["body"] ++ [%{"workflow" => workflow}]} end)
  end

  # Removes the entry at `at`, or at `at` in the loop at `loop`. A loop keeps at least one
  # workflow: the last one is not removed.
  @doc false
  def remove_entry(stage, at, nil),
    do: %{stage | "sequence" => List.delete_at(stage["sequence"], at)}

  def remove_entry(stage, at, loop) do
    update_loop(stage, loop, fn l ->
      if length(l["body"]) > 1, do: %{l | "body" => List.delete_at(l["body"], at)}, else: l
    end)
  end

  # A loop of 2 rounds with `workflow` in it, at the end of the sequence.
  @doc false
  def add_loop(stage, workflow) do
    loop = %{"loop" => %{"rounds" => @rounds, "body" => [%{"workflow" => workflow}]}}
    %{stage | "sequence" => stage["sequence"] ++ [loop]}
  end

  # Removes the loop at `at` and keeps its workflows in its place, in order, each with its
  # return key, which is then a return outside a loop. The loop's
  # `when` and `unless` move onto each workflow, so they run on the tracks the loop ran on;
  # a loop with such a condition and a workflow that has a condition already stays
  # (`loop_blocker/2`).
  @doc false
  def remove_loop(stage, at) do
    case {Enum.at(stage["sequence"], at), loop_blocker(stage, at)} do
      {%{"loop" => %{"body" => body}} = loop, nil} ->
        {before, [_loop | rest]} = Enum.split(stage["sequence"], at)
        condition = Map.take(loop, ["when", "unless"])
        %{stage | "sequence" => before ++ Enum.map(body, &Map.merge(&1, condition)) ++ rest}

      _blocked_or_none ->
        stage
    end
  end

  # The workflow that stops the removal of the loop at `at`: the first of its workflows that
  # has a `when` or an `unless` where the loop has one too, since an entry takes one
  # condition. nil where the removal can go on.
  @doc false
  def loop_blocker(stage, at) do
    case Enum.at(stage["sequence"], at) do
      %{"loop" => %{"body" => body}} = loop ->
        if Enum.any?(["when", "unless"], &Map.has_key?(loop, &1)) do
          entry =
            Enum.find(body, &Enum.any?(["when", "unless"], fn key -> Map.has_key?(&1, key) end))

          entry && entry["workflow"]
        end

      _other ->
        nil
    end
  end

  @doc false
  def has_loop?(stage), do: Enum.any?(stage["sequence"], &Map.has_key?(&1, "loop"))

  defp update_loop(stage, at, fun) do
    sequence =
      List.update_at(stage["sequence"], at, fn
        %{"loop" => loop} = entry -> %{entry | "loop" => fun.(loop)}
        entry -> entry
      end)

    %{stage | "sequence" => sequence}
  end

  ## Inputs and outputs

  @doc false
  def add_artifact(stage, key, type) when key in ["inputs", "outputs"],
    do: Map.update!(stage, key, &(&1 ++ [%{"type" => type, "required" => true}]))

  @doc false
  def remove_artifact(stage, key, at) when key in ["inputs", "outputs"],
    do: Map.update!(stage, key, &List.delete_at(&1, at))

  ## The panel's form

  # The stage with the values of the panel's form, `params`, merged in place: the form
  # changes values, never the shape, which the buttons change.
  @doc false
  def apply_form(stage, params) when is_map(params) do
    stage
    |> put_name(params["name"])
    |> put_description(params["description"])
    |> Map.update!("sequence", &merge_sequence(&1, params["sequence"]))
    |> Map.update!("inputs", &merge_artifacts(&1, params["inputs"]))
    |> Map.update!("outputs", &merge_artifacts(&1, params["outputs"]))
    |> Map.update!("gate", &merge_gate(&1, params["gate"]))
  end

  defp put_name(stage, name) when is_binary(name),
    do: %{stage | "name" => String.slice(name, 0, 60)}

  defp put_name(stage, _name), do: stage

  # A blank description removes the key, so a stage without one is as before. A browser
  # sends a textarea's line breaks as CRLF; the document keeps LF, no white space at the
  # start or the end, and at most 500 code points of whole graphemes
  # (`Apiary.Processes.description/1`).
  defp put_description(stage, text) when is_binary(text) do
    text = Apiary.Processes.description(text)

    if text == "",
      do: Map.delete(stage, "description"),
      else: Map.put(stage, "description", text)
  end

  defp put_description(stage, _text), do: stage

  defp merge_sequence(sequence, %{} = params) do
    if sequence_fits?(sequence, params) do
      for {entry, i} <- Enum.with_index(sequence) do
        case {entry, params[to_string(i)]} do
          {%{"loop" => loop}, %{} = p} ->
            body =
              for {e, j} <- Enum.with_index(loop["body"]),
                  do: merge_entry(e, p["body"][to_string(j)])

            %{
              entry
              | "loop" => %{
                  loop
                  | "rounds" => rounds(p["rounds"], loop["rounds"]),
                    "body" => body
                }
            }

          {entry, p} ->
            merge_entry(entry, p)
        end
      end
    else
      sequence
    end
  end

  defp merge_sequence(sequence, _params), do: sequence

  # Whether the form's rows have the sequence's shape: the same number of rows, with a loop
  # of the same number of workflows at the same places. Only the buttons change the shape.
  # A form that a reconnect recovers does not fit after an unsaved Remove or Remove loop,
  # because mount loads the saved rows; merged by place, its values would go to the wrong
  # rows. A keystroke sent after a button click and before its patch arrives has the old
  # shape too, so that event writes no rows, and the next change event sends the whole form.
  @doc false
  def sequence_fits?(sequence, %{} = params) do
    rows?(sequence, params) and
      sequence
      |> Enum.with_index()
      |> Enum.all?(fn {entry, i} -> entry_fits?(entry, params["#{i}"]) end)
  end

  defp entry_fits?(%{"loop" => %{"body" => body}}, %{"body" => %{} = form}), do: rows?(body, form)
  defp entry_fits?(%{"loop" => _loop}, _form), do: false
  defp entry_fits?(_entry, %{"body" => _form}), do: false
  defp entry_fits?(_entry, form), do: is_map(form)

  # Whether `form`'s keys are the places of `list`: "0", "1", and so on.
  defp rows?(list, form),
    do: MapSet.new(Map.keys(form)) == MapSet.new(0..(length(list) - 1)//1, &to_string/1)

  # A workflow name that breaks the schema's pattern keeps the entry's workflow, and the
  # page shows an error under the field (`workflow_name?/1`).
  defp merge_entry(entry, %{} = p) do
    entry =
      if workflow_name?(p["workflow"]),
        do: %{entry | "workflow" => p["workflow"]},
        else: entry

    entry =
      case p["machine"] do
        nil ->
          entry

        text ->
          if String.trim(text) == "",
            do: Map.delete(entry, "machine"),
            else: Map.put(entry, "machine", String.trim(text))
      end

    merge_return(entry, p)
  end

  defp merge_entry(entry, _p), do: entry

  # An entry's return key (choice 10), from the fields of its fold, which every workflow
  # has, in a loop too (`ApiaryWeb.StagesLive.Inspector`): "Do
  # not return", sent as "", removes the key; a stage sets its `stage`, and makes the key
  # for an entry with none, with the default limit; "Returns at most" from 1 to 10 sets
  # its `limit`, which the key leaves out while it is the default. A number outside 1 to
  # 10 keeps the limit the key has. Every other field of the key stays.
  defp merge_return(%{"return" => %{} = key} = entry, p) do
    case p["return"] do
      "" ->
        Map.delete(entry, "return")

      stage_id when is_binary(stage_id) ->
        %{entry | "return" => key |> Map.put("stage", stage_id) |> put_limit(p["returns"])}

      _none ->
        %{entry | "return" => put_limit(key, p["returns"])}
    end
  end

  defp merge_return(entry, %{"return" => stage_id}) when is_binary(stage_id) and stage_id != "",
    do: Map.put(entry, "return", %{"stage" => stage_id})

  defp merge_return(entry, _p), do: entry

  defp put_limit(key, text) do
    cond do
      not rounds?(text) -> key
      String.to_integer(text) == Runner.returns_limit(key) -> key
      true -> Map.put(key, "limit", String.to_integer(text))
    end
  end

  # Whether `text` is a workflow name the process schema takes
  # (`priv/schemas/process/v1.schema.json`, `workflow_name`): a lower-case letter, then up
  # to 54 lower-case letters, digits and hyphens.
  @doc false
  def workflow_name?(text) when is_binary(text), do: text =~ ~r/\A[a-z][a-z0-9-]{0,54}\z/
  def workflow_name?(_text), do: false

  # The machine types of the document's workflows that break the process schema's pattern
  # (`priv/schemas/process/v1.schema.json`, `machine`), each once: a lower-case letter, then
  # up to 63 lower-case letters, digits and hyphens.
  @doc false
  def invalid_machines(doc) do
    for stage <- Processes.stages(doc),
        entry <- stage["sequence"],
        %{"machine" => machine} <- entry_workflows(entry),
        not machine?(machine),
        uniq: true,
        do: machine
  end

  # The sequence entry at a place such as `#/stages/1/sequence/0`, or
  # `#/processes/0/stages/1/sequence/0` in a v2 document; nil for another place.
  @doc false
  def entry_at(doc, path) do
    with {%{"sequence" => sequence}, rest} <- stage_at(doc, path),
         [_all, entry] <- Regex.run(~r{^/sequence/(\d+)}, rest) do
      Enum.at(sequence, String.to_integer(entry))
    else
      _other -> nil
    end
  end

  @doc false
  # stage_at/2 is the stage at a place such as `#/stages/1/name`, or
  # `#/processes/0/stages/1/name` in a v2 document, with the rest of the place
  # (`"/name"`); nil for another place, or a stage the document does not have.
  def stage_at(doc, path) when is_binary(path) do
    stages_of = fn
      nil -> doc["stages"]
      process -> (Enum.at(Processes.processes(doc), String.to_integer(process)) || %{})["stages"]
    end

    case Regex.run(~r{^#/(?:processes/(\d+)/)?stages/(\d+)(.*)$}, path) do
      [_all, process, index, rest] ->
        process = if process == "", do: nil, else: process

        case Enum.at(List.wrap(stages_of.(process)), String.to_integer(index)) do
          %{} = stage -> {stage, rest}
          _none -> nil
        end

      nil ->
        nil
    end
  end

  def stage_at(_doc, _path), do: nil

  # Whether the entry is a loop with more workflows than the process schema takes
  # (`priv/schemas/process/v1.schema.json`, `loop_entry`).
  @doc false
  def loop_too_long?(%{"loop" => %{"body" => body}}), do: length(body) > 10
  def loop_too_long?(_entry), do: false

  # Whether a workflow of the sequence entry, or of any entry in the stage, has one of
  # the machine types in `machines`.
  @doc false
  def machine_in?(%{"sequence" => sequence}, machines),
    do: Enum.any?(sequence, &machine_in?(&1, machines))

  def machine_in?(entry, machines),
    do: Enum.any?(entry_workflows(entry), &(&1["machine"] in machines))

  defp entry_workflows(%{"loop" => %{"body" => body}}), do: body
  defp entry_workflows(entry), do: [entry]

  defp machine?(text), do: text =~ ~r/\A[a-z][a-z0-9-]{0,63}\z/

  defp rounds(text, previous), do: if(rounds?(text), do: String.to_integer(text), else: previous)

  # Whether a loop's rounds, as the form sends them, are a whole number from 1 to 10.
  @doc false
  def rounds?(text) when is_binary(text) do
    case Integer.parse(text) do
      {n, ""} -> n in 1..10
      _other -> false
    end
  end

  def rounds?(_text), do: false

  defp merge_artifacts(list, %{} = params) do
    if rows?(list, params) do
      for {item, i} <- Enum.with_index(list) do
        case params[to_string(i)] do
          %{} = p ->
            item =
              if is_binary(p["type"]) and p["type"] != "",
                do: %{item | "type" => p["type"]},
                else: item

            if is_binary(p["required"]),
              do: %{item | "required" => p["required"] == "true"},
              else: item

          _other ->
            item
        end
      end
    else
      list
    end
  end

  defp merge_artifacts(list, _params), do: list

  # A gate with no approval offers no track (`priv/schemas/process/v1.schema.json`, `gate`).
  defp merge_gate(gate, %{"kind" => "none"}),
    do: gate |> Map.put("kind", "none") |> Map.drop(["approvers", "tracks"])

  defp merge_gate(gate, %{"kind" => "person"} = p) do
    approvers =
      case p["approvers"] do
        "named" ->
          %{"members" => Enum.filter(List.wrap(p["named"]), &(is_binary(&1) and &1 != ""))}

        "members" ->
          "members"

        _other ->
          gate["approvers"] || "members"
      end

    gate |> Map.put("kind", "person") |> Map.put("approvers", approvers)
  end

  defp merge_gate(gate, _p), do: gate
end

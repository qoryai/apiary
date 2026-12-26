defmodule ApiaryWeb.StagesLive.Editor do
  # The edits of a process document on the Stages canvas and its inspector, for every
  # page that edits one: the Workflows page and Instance settings › Workspace types. The
  # page's socket has `draft` (the document), `selected` (a stage's id), `declared` (the
  # workflows offered), `types` (the artifact types offered, each with a `name`),
  # `notice`, `save_note`, `save_errors`, `stage_errors`, `rounds_errors`,
  # `workflow_errors`, `refused_machines` and `machine_types`. Each
  # function takes the page's `refresh`, which checks the draft and pushes the canvas's
  # view ("stages:view").
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Phoenix.Component, only: [assign: 2]

  alias Apiary.Lingo.Domain
  alias Apiary.Processes
  alias ApiaryWeb.StagesLive.{Draft, Words}

  @events ~w(reorder move add_stage remove_stage edit_stage edit_process add_entry
             remove_entry add_loop remove_loop add_artifact remove_artifact)

  @process_events ~w(add_process reorder_processes move_process change_process)

  @doc false
  # The events `edit_event/4` takes.
  def events, do: @events

  @doc false
  # The events `process_event/4` takes: the lanes of a `qory.process/v2` document, on the
  # Workflows page alone. Its socket also has `process` (a process's id),
  # `process_limit_refused` and `process_limit_resets`.
  def process_events, do: @process_events

  @doc false
  # process_event/4 is the socket after the edit `event` of a lane or of the process
  # panel, with `params`.
  def process_event("add_process", _params, socket, refresh) do
    workflow = first_workflow(socket)
    names = Map.get(socket.assigns, :workflow_names, %{})
    {draft, id} = Draft.add_process(socket.assigns.draft, workflow, process_name(names, workflow))

    socket
    |> assign(draft: draft, process: id, save_errors: [], notice: nil, save_note: nil)
    |> refresh.()
  end

  def process_event("reorder_processes", %{"ids" => ids}, socket, refresh),
    do: edit(socket, &Draft.reorder_processes(&1, ids), refresh)

  def process_event("move_process", %{"id" => id, "by" => by}, socket, refresh)
      when by in ["-1", "1"],
      do: edit(socket, &Draft.move_process(&1, id, String.to_integer(by)), refresh)

  # A round limit outside 1 to 10 keeps the process as it was, with an error under the
  # field; an id that changes with each refusal replaces the field, so it shows the
  # process's limit again.
  def process_event("change_process", %{"process" => %{"id" => id} = params}, socket, refresh)
      when is_binary(id) do
    names = Map.get(socket.assigns, :workflow_names, %{})

    case Draft.apply_process_form(socket.assigns.draft, id, params, names) do
      {:ok, draft} ->
        socket |> assign(process_limit_refused: false) |> edit(fn _draft -> draft end, refresh)

      {:error, :round_limit} ->
        assign(socket,
          process_limit_refused: true,
          process_limit_resets: socket.assigns.process_limit_resets + 1
        )
    end
  end

  def process_event(_event, _params, socket, _refresh), do: socket

  @doc false
  # edit_event/4 is the socket after the edit `event`, with `params`, of the canvas or the
  # inspector.
  def edit_event("reorder", %{"ids" => ids}, socket, refresh),
    do: edit(socket, &Draft.reorder(&1, ids), refresh)

  def edit_event("move", %{"id" => id, "by" => by}, socket, refresh) when by in ["-1", "1"],
    do: edit(socket, &Draft.move(&1, id, String.to_integer(by)), refresh)

  # A "+" on the canvas: a new stage at place `at`, after the stage before it.
  def edit_event("add_stage", params, socket, refresh) do
    draft = socket.assigns.draft
    {draft, id} = Draft.add_stage(draft, new_name(draft), at(params["at"]))

    socket |> assign(draft: draft, selected: id, save_errors: [], notice: nil) |> refresh.()
  end

  def edit_event("remove_stage", %{"id" => id}, socket, refresh) do
    socket = edit(socket, &Draft.remove_stage(&1, id), refresh)

    selected =
      if Processes.stage(socket.assigns.draft, socket.assigns.selected),
        do: socket.assigns.selected,
        else: first_id(socket.assigns.draft)

    socket |> assign(selected: selected) |> refresh.()
  end

  # A loop's rounds or a workflow's most returns outside 1 to 10 keep the number the entry
  # had, and show an error under the field: the form is novalidate, so the browser does
  # not check them. A workflow name
  # that breaks the schema's pattern keeps the entry's workflow the same way.
  #
  # The form's values go to the stage in its `id`, which becomes the selected stage. After a
  # reconnect, mount selects the first stage and LiveView's form recovery then sends the
  # form as it stood, for the stage it showed. With no such stage in the draft, such as an
  # unsaved stage that the reconnect lost, the values are ignored. So are a recovered form's
  # rows that do not fit the stage's (`Draft.sequence_fits?/2`), with their errors.
  def edit_event("edit_stage", %{"stage" => params}, socket, refresh) when is_map(params) do
    case Processes.stage(socket.assigns.draft, params["id"]) do
      nil ->
        socket

      stage ->
        form = if fits?(stage, params), do: params, else: %{}

        socket
        |> assign(selected: params["id"])
        |> edit_selected(&Draft.apply_form(&1, params), refresh)
        |> assign(
          rounds_errors: rounds_errors(form),
          workflow_errors: workflow_errors(form, stage)
        )
    end
  end

  def edit_event("edit_process", %{"process" => %{"machine" => machine}}, socket, refresh),
    do: edit(socket, &Draft.put_machine(&1, machine), refresh)

  def edit_event("add_entry", params, socket, refresh),
    do:
      edit_selected(
        socket,
        &Draft.add_entry(&1, first_workflow(socket), at(params["loop"])),
        refresh
      )

  def edit_event("remove_entry", params, socket, refresh),
    do:
      edit_selected(
        socket,
        &Draft.remove_entry(&1, at(params["at"]), at(params["loop"])),
        refresh
      )

  def edit_event("add_loop", _params, socket, refresh),
    do: edit_selected(socket, &Draft.add_loop(&1, first_workflow(socket)), refresh)

  # A loop whose condition cannot move onto a workflow that has one stays, with the reason
  # above the canvas (`Draft.loop_blocker/2`).
  def edit_event("remove_loop", %{"at" => at}, socket, refresh) do
    stage = Enum.find(Draft.stages(socket.assigns.draft), &(&1["id"] == socket.assigns.selected))

    case stage && Draft.loop_blocker(stage, at(at)) do
      workflow when is_binary(workflow) ->
        name =
          Apiary.Stages.workflow_name(Map.get(socket.assigns, :workflow_names, %{}), workflow)

        socket |> assign(save_errors: [Words.loop_kept(name)], notice: nil) |> refresh.()

      _none ->
        edit_selected(socket, &Draft.remove_loop(&1, at(at)), refresh)
    end
  end

  def edit_event("add_artifact", %{"key" => key}, socket, refresh)
      when key in ["inputs", "outputs"],
      do: edit_selected(socket, &Draft.add_artifact(&1, key, first_type(socket)), refresh)

  def edit_event("remove_artifact", %{"key" => key, "at" => at}, socket, refresh)
      when key in ["inputs", "outputs"],
      do: edit_selected(socket, &Draft.remove_artifact(&1, key, at(at)), refresh)

  @doc false
  # The id of the first stage of the canvas's column (`Draft.stages/1`), nil for none.
  def first_id(doc) do
    case Draft.stages(doc) do
      [%{"id" => id} | _] -> id
      _none -> nil
    end
  end

  @doc false
  # refused_document/3 shows the errors of a refused save of the draft. A duplicate id or
  # name shows next to the name of the stage it is in (the first such stage is selected),
  # an unchanged document next to Save, and every other error above the canvas. The schema
  # reports a workflow's machine type at its entry (`oneOf`), so `refused_machines` comes
  # from the values: each shows on the rows with that value, where a fold may be closed.
  # With no such duplicate, the selected stage stays if a refused value is in it, and
  # otherwise the first stage with a refused value is selected, so its marks show. The
  # instance's machine types are read again, so the pickers drop a type removed since mount.
  def refused_document(socket, errors, refresh) do
    draft = socket.assigns.draft
    errors = most_specific(errors)

    # A duplicate, and any error in a stage's name, show next to that name.
    {at_stage, rest} =
      Enum.split_with(
        errors,
        &(&1.error in [:duplicate_stage_id, :duplicate_stage_name] or
            Regex.match?(~r{^#/(?:processes/\d+/)?stages/\d+/name$}, &1.path))
      )

    {unchanged, rest} = Enum.split_with(rest, &(&1.error == :unchanged))

    refused_machines = Draft.invalid_machines(draft)
    # The Workflows page has the workspace's workflow names; the Workspace types page none.
    names = Map.get(socket.assigns, :workflow_names, %{})

    refused_stages = Enum.map(rest, &stage_at(draft, &1.path))

    # A refused machine type has its line from `banner/1`, while its rows show the mark.
    rest = Enum.reject(rest, &refused_machine?(&1.path, draft, refused_machines))

    stage_errors =
      Enum.reduce(at_stage, %{}, fn error, acc ->
        case stage_at(draft, error.path) do
          nil ->
            acc

          id ->
            Map.update(
              acc,
              id,
              [Words.refusal(error, draft, names)],
              &(&1 ++ [Words.refusal(error, draft, names)])
            )
        end
      end)

    selected = socket.assigns.selected

    first =
      Enum.find_value(Draft.stages(draft), fn stage ->
        Map.has_key?(stage_errors, stage["id"]) && stage["id"]
      end) || if(selected in refused_stages, do: selected) ||
        Enum.find_value(Draft.stages(draft), selected, &(&1["id"] in refused_stages && &1["id"]))

    # Read once per save, and only for a schema of type settings that fails a value.
    qory? = Enum.any?(rest, &(&1.error == :type_settings_schema)) and qory?(socket)

    socket
    |> field_errors_of(first)
    |> assign(
      stage_errors: stage_errors,
      refused_machines: refused_machines,
      machine_types: Apiary.MachineTypes.list(),
      save_note: if(unchanged != [], do: Words.refusal(hd(unchanged), draft)),
      save_errors: rest |> Enum.map(&save_words(&1, draft, qory?, names)) |> Enum.uniq(),
      selected: first
    )
    |> refresh.()
  end

  # A schema of type settings that fails a value, where the version the save starts from
  # comes from the Qory harness: the person cannot change the Qory harness.
  defp save_words(%{error: :type_settings_schema}, _draft, true, _names),
    do: Words.qory_type_settings()

  defp save_words(error, draft, _qory?, names), do: Words.refusal(error, draft, names)

  # The Workspace types page edits a `TypeTemplate`, which no save checks against a schema
  # of type settings: not the Qory harness.
  defp qory?(%{assigns: %{base: %Apiary.Processes.Version{} = base}}),
    do: Apiary.Processes.harness_template(base)["source"] == "qory"

  defp qory?(_socket), do: false

  # The error lines above the canvas: those of the last save, then one for each stage whose
  # rows show a refused machine type, so a line goes when its last mark goes.
  @doc false
  def banner(%{save_errors: errors, draft: draft, refused_machines: refused}) do
    marked =
      for stage <- Draft.stages(draft),
          Draft.machine_in?(stage, refused),
          do: Words.fields_marked(stage["name"])

    Enum.uniq(errors ++ marked)
  end

  # Whether the error at `path` is a refused machine type alone. The schema reports that at
  # the sequence entry (`oneOf`), as it does a loop that is too long.
  defp refused_machine?(path, draft, refused) do
    case Draft.entry_at(draft, path) do
      %{} = entry -> Draft.machine_in?(entry, refused) and not Draft.loop_too_long?(entry)
      _other -> false
    end
  end

  # The rounds and workflow errors are by place on the selected stage, so another stage
  # starts without them, as it does when a person selects it.
  defp field_errors_of(%{assigns: %{selected: selected}} = socket, selected), do: socket

  defp field_errors_of(socket, _selected),
    do: assign(socket, rounds_errors: %{}, workflow_errors: %{})

  # JSV also reports each place above a wrong value (`#`, `#/stages`, `#/stages/0` for a
  # wrong `#/stages/0/name`), which says no more than "a value is not valid"; only the
  # deepest error of each place is shown.
  defp most_specific(errors) do
    Enum.reject(errors, fn error ->
      Enum.any?(errors, &String.starts_with?(&1.path, error.path <> "/"))
    end)
  end

  # The id of the stage at a place such as `#/stages/1/name`, or
  # `#/processes/0/stages/1/name` in a v2 document.
  defp stage_at(draft, path) do
    case Draft.stage_at(draft, path) do
      {stage, "/" <> _field} -> stage["id"]
      _none -> nil
    end
  end

  defp edit(socket, fun, refresh),
    do:
      socket
      |> assign(
        draft: fun.(socket.assigns.draft),
        notice: nil,
        save_note: nil,
        rounds_errors: %{},
        workflow_errors: %{}
      )
      |> refresh.()

  # Each workflow field whose name breaks the pattern, by its entry's place: "0" for the
  # first entry, "1-0" for the first workflow of a loop in the second.
  defp workflow_errors(%{"sequence" => %{} = sequence}, stage) do
    for {i, entry} <- sequence,
        is_map(entry),
        {place, name} <- workflow_names(i, entry),
        not Draft.workflow_name?(name),
        not unnamed_kept?(stage, place, name),
        into: %{},
        do: {place, Words.workflow_refused()}
  end

  defp workflow_errors(_params, _stage), do: %{}

  # An empty name for an entry that has no workflow: the dropdown's empty option, which a
  # change of another field sends. The entry stays without one, with no error.
  defp unnamed_kept?(stage, place, ""), do: entry_workflow(stage, place) in [nil, ""]
  defp unnamed_kept?(_stage, _place, _name), do: false

  # The workflow of the entry at `place`, "0" or "1-0" in a loop; :none for no entry there.
  defp entry_workflow(stage, place) do
    entry =
      case place |> String.split("-") |> Enum.map(&at/1) do
        [i] when is_integer(i) ->
          Enum.at(stage["sequence"], i)

        [i, j] when is_integer(i) and is_integer(j) ->
          case Enum.at(stage["sequence"], i) do
            %{"loop" => %{"body" => body}} -> Enum.at(body, j)
            _other -> nil
          end

        _other ->
          nil
      end

    case entry do
      %{"workflow" => workflow} -> workflow
      _none -> :none
    end
  end

  defp workflow_names(i, %{"body" => %{} = body}),
    do: for({j, %{"workflow" => name}} <- body, do: {"#{i}-#{j}", name})

  defp workflow_names(i, %{"workflow" => name}), do: [{i, name}]
  defp workflow_names(_i, _entry), do: []

  # A loop's rounds and a workflow's "Returns at most" (choice 10) outside 1 to 10, by the
  # entry's place: "1" for a loop's rounds and for a workflow outside a loop, which has at
  # most one of the two fields, and "1-0" for a workflow in the loop at 1.
  defp rounds_errors(%{"sequence" => %{} = sequence}) do
    for {i, entry} <- sequence, {place, error} <- count_errors(i, entry), into: %{} do
      {place, error}
    end
  end

  defp rounds_errors(_params), do: %{}

  defp count_errors(i, entry) do
    body = if is_map(entry) and is_map(entry["body"]), do: entry["body"], else: %{}

    for {place, row} <- [{i, entry} | Enum.map(body, fn {j, row} -> {"#{i}-#{j}", row} end)],
        error = count_refused(row),
        do: {place, error}
  end

  defp count_refused(%{"rounds" => text}),
    do: if(not Draft.rounds?(text), do: Words.rounds_refused())

  defp count_refused(%{"returns" => text}),
    do: if(not Draft.rounds?(text), do: Words.returns_refused())

  defp count_refused(_entry), do: nil

  defp fits?(stage, %{"sequence" => %{} = form}),
    do: Draft.sequence_fits?(stage["sequence"], form)

  defp fits?(_stage, _params), do: true

  defp edit_selected(%{assigns: %{selected: nil}} = socket, _fun, _refresh), do: socket

  defp edit_selected(socket, fun, refresh),
    do: edit(socket, &Draft.update_stage(&1, socket.assigns.selected, fun), refresh)

  defp at(nil), do: nil

  defp at(text) when is_binary(text) do
    case Integer.parse(text) do
      {n, ""} when n >= 0 -> n
      _other -> nil
    end
  end

  # The first workflow offered, else the first of the type's template in the Qory harness:
  # at the commit the workspace's harness settings choose
  # (`Apiary.Harnesses.Qory.workspace_commit/1`), at `main`'s on a workspace type's page.
  defp first_workflow(socket) do
    {commit, domain} =
      case socket.assigns do
        %{current_scope: %{workspace: %Apiary.Organisations.Workspace{} = workspace}} ->
          {Apiary.Harnesses.Qory.workspace_commit(workspace), Domain.for_workspace(workspace)}

        %{type: type} ->
          {Apiary.Harnesses.Qory.current(), Domain.for_type(type)}
      end

    List.first(socket.assigns.declared) ||
      List.first(Apiary.Processes.qory_workflows(commit, Domain.definition(domain).template))
  end

  defp first_type(socket), do: List.first(socket.assigns.types).name

  defp new_name(doc) do
    names = MapSet.new(Draft.stages(doc), & &1["name"])

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> gettext("New stage")
      n -> gettext("New stage %{number}", number: n)
    end)
    |> Enum.find(&(not MapSet.member?(names, &1)))
  end

  @doc false
  # process_name/2 is the name of a process of one step that runs `workflow`: the name
  # `names` gives the workflow, else "No workflow" for nil.
  def process_name(names, workflow) when is_binary(workflow),
    do: Apiary.Stages.workflow_name(names, workflow)

  def process_name(_names, nil), do: gettext("No workflow")
end

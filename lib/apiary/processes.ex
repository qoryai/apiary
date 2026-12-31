defmodule Apiary.Processes do
  @moduledoc """
  A workspace's process: its stages in order, each with its name, an optional
  description (plain text, at most 500 characters), its inputs, its sequence of
  workflows, its outputs and its gate, as one document of
  `priv/schemas/process/v1.schema.json`, or as a `qory.process/v2` document of
  `priv/contract/harness/v1/process.schema.json` that holds several processes
  (`validate/1`). Each save is a new version
  (`Apiary.Processes.Version`), numbered within the workspace.

  ## Processes

  A `qory.process/v2` document holds every process of the workspace, in `processes`. The
  order of the list is the rank. Each process has its `id` (`pr_` and 10 Crockford
  base32 characters), its name, its stages, and, where the file gives them, its `start`,
  `start_stage`, `then`, `round_limit`, `access` and `machine`; the document has
  `chain_limit`, `tracks` and `machine`. They are stored and exported as read. A
  `qory.process/v1` document reads as one process that starts at take in
  (`processes/1`). qory checks that no two stages of the file have one id, so a stage is
  found by its id in any process (`stage/2`, `process_of/2`).

  ## Versions

  A workspace is made with version 1, the process of the template it is made from, and
  `template` records where that came from, with the keys `source` (`qory` or
  `repository`), `git`, `commit`, `module`, `stack`, `type` and `version`. The Qory
  template's process is the newest version of the type's default process
  (`Apiary.Processes.TypeTemplates.newest/1`, `copy_qory_template/1`). A template of a
  harness source is copied as it was read (`copy_template/4`), and `version` is nil. In
  both, `type` is the template file's `type`, the same value as `workspaces.type`.

  A workspace made with no template gets a copy of that newest version with its `{type,
  number}` as its `template` (`copy_default/1`). One made another way, before the process
  was kept or by a test that inserts it, gets that copy the first time `current/1` reads it.

  A save (`save/4`) makes a new current version, and the version before it past. A work
  item keeps no version: its next run takes the workspace's current one
  (`version_for/1`), in the stage it is in, with its approvals and outputs as they are. A
  run keeps the version it was claimed on, and finishes on it. A save of edits turns off the workspace's switch that keeps the
  process at the latest commit of its harness (`Apiary.Processes.HarnessUpdate`), which
  saves versions made from the harness (`save_harness/5`). Such a version keeps the
  record of its harness commit in `template`, as version 1 of a template does. A run
  composes the newest commit of the branch its harness follows, read at its claim
  (Apiary.Dispatches.HarnessReads). A save with `trial: true` makes a trial instead, and
  leaves the current version as it is: an owner or an admin makes it current
  (`make_current/2`) or drops it (`drop_trial/2`).

  ## Who

  Every change asks `process.edit` (owners and admins), of the feature `workflow_model`,
  and leaves one entry of it in the audit trail, in its transaction: `details.change` is
  `save`, `save_trial`, `make_current` or `drop_trial`, with the version's public id
  (`version_id`) and `number`, and is the workspace's. Reading asks no action, and neither does the copy of the default.

  ## Workflows and types

  A stage's sequence names workflows that the workspace's harness declares
  (`declared_workflows/1`, `workflow_declaration/2`), as the workspace keeps them from
  the last read of its harness source (`record_declared/2`, `declared_snapshot/1`). A
  save keeps a name the harness does not declare; `placement_check/3` lists it, as it
  lists a type the workspace does not have and an input that no earlier stage outputs.

  ## A workflow's overrides

  A workflow's overrides are its model choice in the workspace (level 4 of
  Apiary.ModelChoices) and its time limit in the workspace (Apiary.TimeLimits). They are
  kept while the workspace's current version or a trial has the workflow, or a run of the
  workflow has not ended (Apiary.Processes.kept_workflows/1): a claim reads a queued
  run's settings, again after a lease lapses. The pages show the overrides of the kept
  workflows, the ones a run uses. When none of these places keeps a workflow, its
  overrides are deleted (Apiary.Processes.delete_leftovers/2):

    * in the transaction of a save, a make current and a drop of a trial,
      under the workspace's row these hold, after the change, so the kept workflows
      include those of the version the change makes current;
    * after a work item is closed or undone, or a run of the workflow ends, by
      `Apiary.Processes.LeftoversJob`, which that change enqueues in its transaction and
      which runs once it commits, under the workspace's row: the change holds the work
      item's row or the run's, which come after the workspace's in the lock order
      (docs/access.md).

  With the feature `workflow_model` off, a run reads the workflow of the one row with a
  workflow at its places, the row Workspace settings › Harness saves, whatever the
  process has. So no override is a leftover, and none of these deletes runs.

  Each delete leaves the audit entry of a removal, `choice_removed`
  (`model_choice.write`) or `time_limit_removed` (`time_limit.edit`), with
  `details.cause` `workflow_not_in_use`.

  ## Tracks

  The document's `tracks` are the tracks a gate can offer, and a gate's `tracks` lists the
  ids it offers, in order. The first is the default: an approval that picks none records
  it, unless a run proposed another track the gate offers or the work item is on one the
  gate offers. A track that skips a stage the work item already entered in its current
  take in, as after a move back, is not offered: it is never recorded by default, and the
  default is the first track that skips none. A work item on the gate's first track is
  offered no switch to another track at an escalation, and no escalation offers a switch
  to a track that skips such a stage.

  ## A first attempt

  A workflow entry outside a loop takes `first_attempt: true` (default false). When its run
  ends `passed`, the rest of the stage's sequence is passed over and the stage goes on to
  its output checks and its gate (the stage runner, lib/apiary/stages/runner.ex). Another
  verdict acts as for any entry. A loop's body refuses the key (`:schema`), because `passed`
  already leaves a loop.

  ## No full suite

  A workflow entry sets `full_suite` to false, in a loop's body too: its run's type
  settings have `full_suite` false, so no full test suite runs after its session, as for
  a workflow whose checks fail by design (`Apiary.Lingo.Domain.Software`). Left out, the
  workspace type's rule decides. Any other value, `true` too, is refused (`:schema`).

  An output takes `when` and `unless` like an input, with `{track: ID}` or `{input: T}`. It
  is required only while no condition holds it back, so a stage whose required output is
  held back goes on to its gate without it.

  ## One run for a stage

  A stage takes `shared_run: true` (default false, `shared_run?/1`): its workflow entries,
  those in a loop's body included, run as sessions of one run, on one machine. Every
  entry of such a stage runs on the same machine type (the entry's `machine`, else the
  document's, else `default`), and its entries have one access level, or `read` entries
  beside entries of one other level, `write-no-push` or `write`, so a save fails when two
  entries differ in machine type or the access levels mix in any other way
  (`:shared_run_differs`). An entry's level is the lowest of its `access`, its process's
  `access` and the level its workflow declares in the workspace's harness at a save, and in
  the run's harness at the claim (`shared_access/2`). The run has the highest level of its
  entries (`shared_level/2`), and `write` where that is `write-no-push` and the harness
  gives no workflow of the stage `write`: it pushes its merge of the base.

  The run of such a stage takes keys of at most 6 model providers, one provider per
  session, and starts on the provider of its first workflow's model choice. Given the
  workspace's model choices (`validate/3`, `workspace_models/2`), a save also fails when
  the stage's workflows, with their fallbacks, use more than 6 providers
  (`:too_many_providers`), when a workflow has no model choice and the runtime it then
  runs on cannot use a provider that the stage's runs can start on
  (`:model_choice_missing`), or when a workflow's session would have no key in the run:
  its provider has no model key, or its runtime uses another API of a provider that an
  earlier workflow uses (`:session_key_missing`), as `shared_models/3` checks.

  ## The handover for review

  A stage takes `hands_over: true` (default false, `hands_over?/1`): from the first stage
  with it on, in the order of the document's stages, a work item's change is handed over
  for people to review. A work item is handed over while its stage is that stage or a
  later one (`handed_over?/2`), and no longer when it moves back before it. A work item
  with no stage, a stage the document does not have, or a document with no stage marked
  is not handed over. Each `change_request` entry carries the fact as `handed_over`, and
  a change of it writes the entry again. A save accepts the mark on any stage, and on
  more than one.

  ## Export

  `export/1` writes the current version, with the workspace type's texts and the
  workspace's artifact types, as a `process.yaml` (`Apiary.Processes.Export`). Its caller
  checks `process.edit`. A download writes no audit entry.
  """

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, warn: false

  alias Apiary.{Access, Audit, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{CustomSchema, Format, Type}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.Qory
  alias Apiary.Kinds.{Bounds, Schema}
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Processes.{Export, HarnessUpdate, TypeTemplate, TypeTemplates, Version}
  alias Apiary.Stacks.{Sources, Stack}
  alias Apiary.Stages.{Escalation, GateDecision}
  alias Apiary.WorkItems.WorkItem

  @schema ["schemas", "process", "v1.schema.json"]
  # qory's schema of a factory's process.yaml, which defines a v2 document.
  @file_schema ["contract", "harness", "v1", "process.schema.json"]
  # Where the process dictionary keeps the version of the member's act that runs now
  # (`in_version/2`).
  @act_version {__MODULE__, :act_version}

  # A document over these is refused before the schema reads it (`Apiary.Kinds.Bounds`).
  # They leave room for the fields the schema does not list, which a save keeps.
  @limits [list: 64, members: 64, nodes: 20_000, string: 4_096, depth: 16]

  # The most code points of a stage's description (`priv/schemas/process/v1.schema.json`).
  @description_limit 500

  # Crockford base32 without i, l, o and u, as `Apiary.PublicId` writes its ids.
  @alphabet ~c"0123456789abcdefghjkmnpqrstvwxyz"

  # A snapshot keeps at most this many names; a read lists at most 20 stacks.
  @max_declared 1_000

  @typedoc "A process document, decoded JSON with string keys."
  @type document :: map

  @typedoc """
  A refusal of a document by `validate/1`: where it is, as JSV writes a place (`#` for
  the document, `#/stages/1/name` for the name of the second stage), and why. `:too_large` for a document over the limits; `:schema` for one the
  schema refuses, with the schema's keyword as `detail`; `:output_not_allowed` for an
  output of a type that Qory Apiary alone writes (`Type.input_only/0`), with the type as
  `detail`; `:duplicate_stage_id` and
  `:duplicate_stage_name` for the second stage with an id or a name another stage has
  (names compared trimmed and without case); `:return_not_earlier` for a workflow entry's
  `return` whose stage is neither one before the entry's stage nor the entry's stage;
  `:return_in_loop_other_stage` for the `return` of a workflow entry in a loop whose stage
  is not the entry's stage; `:condition_input` for a condition
  `{input: T}`, or `{input: T, changed: true}`, in `when` or `unless` on a stage, an input,
  an output, a loop or a workflow entry, where `T` is no output of an earlier stage, with
  `T` as `detail`;
  `:condition_track` for a condition `{track: ID}` where no earlier stage's gate offers `ID`,
  with `ID` as `detail`; both refuse any condition on the first stage;
  `:condition_changed_entry_only` for `changed: true` in a condition on a stage, an input,
  an output or a loop, at the place of the key `changed`;
  `:condition_feedback_entry_only` for a condition `{feedback: new}` on a stage, an input,
  an output or a loop, at the place of the key `feedback`;
  `:condition_both` for a stage, an input, an output, a loop or a workflow entry with both
  `when` and `unless`; `:duplicate_track_id` for the second track with an id; `:gate_track`
  for a track id in a gate's `tracks` that the document's `tracks` do not declare;
  `:gate_none_tracks` for tracks on a gate of kind `none`;
  `:shared_run_differs` for the first workflow entry of a stage with `shared_run: true`
  whose access level makes a mix that one run cannot have with the entries before it, or
  that differs from the stage's first entry in its machine type, with `:access` or
  `:machine` as `detail`, one error for each of the two, and
  `{:access, workflow, level, other}` in place of `:access` where the harness's level for
  `workflow`, `level`, lowers its entry's, and the harness setting `workflow` to `other`
  lets the stage's entries share one run (`shared_access/2`);
  `:too_many_providers`, `:model_choice_missing` and `:session_key_missing` for a stage
  with `shared_run: true` whose model choices do not fit one run, with the detail of
  `shared_models/3`;
  `:unchanged` for a save of the document of the version it starts from.
  """
  @type error :: %{path: String.t(), error: atom, detail: term}

  @typedoc "A difference `diff/2` lists: what changed, the stage's id (nil for the document), and how."
  @type change ::
          {:stage_added
           | :stage_removed
           | :stage_renamed
           | :stage_moved
           | :description_changed
           | :sequence_changed
           | :inputs_changed
           | :outputs_changed
           | :gate_changed
           | :condition_changed
           | :tracks_changed
           | :machine_changed
           | :process_added
           | :process_removed
           | :process_order_changed
           | :process_start_changed, String.t() | nil, map}

  @typedoc """
  A finding of `placement_check/3`, with the stage's id.
  """
  @type finding ::
          {:missing_workflow, String.t(), String.t()}
          | {:missing_type, String.t(), String.t()}
          | {:input_not_output, String.t(), String.t()}

  @typedoc """
  What the harness declares of a workflow: its name, its access level (nil where Qory
  Apiary does not keep it), and the artifact types it reads (nil for any type).
  """
  @type declaration :: %{
          name: String.t(),
          access: :read | :write_no_push | :write | nil,
          reads: [String.t()] | nil
        }

  ## The document

  @doc """
  default_document/1 is the default process of a workspace type, given as its domain
  (`Apiary.Lingo.Domain`, a module or its name) or a workspace: the process of the
  template of the type's definition (Apiary.Harnesses.Qory.template/2), as the stored
  files of the Qory harness have it, at the commit of `main` for a domain, and at the
  commit the workspace's harness settings choose for a workspace
  (Apiary.Harnesses.Qory.workspace_commit/1). Nil where the files of that commit are not
  kept, or have no such template.
  """
  @spec default_document(module | String.t() | %Workspace{}) :: document | nil
  def default_document(%Workspace{} = workspace),
    do: template_process(Qory.workspace_commit(workspace), template_module(workspace))

  def default_document(name) when is_binary(name),
    do: default_document(Map.fetch!(Domain.domains(), name))

  def default_document(domain), do: template_process(Qory.current(), template_module(domain))

  # The module of the Qory harness with the template of a workspace's type, or a domain's.
  defp template_module(%Workspace{} = workspace),
    do: template_module(Domain.for_workspace(workspace))

  defp template_module(domain), do: Domain.definition(domain).template

  defp template_process(commit, module) do
    case Qory.template(commit, module) do
      %{process: process} -> process
      nil -> nil
    end
  end

  @doc """
  template/1 is what a workspace of the domain `domain` (a module, or a workspace) keeps
  of the default it copies: `%{"type" => key, "version" => number}`, the key of the
  domain's definition (`Apiary.Lingo.Domain.Definition`) and the number of the newest
  version of the type's default process (`Apiary.Processes.TypeTemplates.newest/1`).
  """
  @spec template(module | %Workspace{}) :: %{String.t() => term}
  def template(%Workspace{} = workspace), do: template(Domain.for_workspace(workspace))

  def template(domain) when is_atom(domain) do
    key = Domain.definition(domain).key
    %{"type" => key, "version" => TypeTemplates.newest(key).number}
  end

  @doc """
  type_texts/1 is what a page shows of the workspace type of `version`, a version of the
  type's default process: its name, its summary and its description, the "How it works"
  text. Each is the version's text where it has one (`Apiary.Processes.TypeTemplate`),
  else the text the release ships (`type_text_defaults/1`).

  Given the key of a type instead, the version is the newest
  (`Apiary.Processes.TypeTemplates.newest/1`). Where there is none, as before the Qory
  harness is first read, each text is the one the release ships.
  """
  @spec type_texts(TypeTemplate.t() | String.t()) :: %{TypeTemplate.text() => String.t() | nil}
  def type_texts(type) when is_binary(type) do
    case TypeTemplates.newest(type) do
      nil -> type_text_defaults(type)
      version -> type_texts(version)
    end
  end

  def type_texts(%TypeTemplate{} = version) do
    for {text, default} <- type_text_defaults(version.type),
        into: %{},
        do: {text, Map.fetch!(version, text) || default}
  end

  @doc """
  type_text_defaults/1 is the texts of the workspace type with the key `type` where no
  version has texts saved: the texts of the type's template in the Qory harness at the
  commit of `main` (Apiary.Harnesses.Qory.texts/2), in English, where that template's
  `type` is `type`. Any other type, and each before the Qory harness is first read, has its
  `c:Apiary.Lingo.Domain.type_name/0` as its name and its
  `c:Apiary.Lingo.Domain.type_line/0` as its summary, translated in the locale of the
  caller's process, with no description. For a key no type has, the name is the key, with
  no summary or description.
  """
  @spec type_text_defaults(String.t()) :: %{TypeTemplate.text() => String.t() | nil}
  def type_text_defaults(type) when is_binary(type) do
    case Enum.find(Domain.choices(), &(Domain.definition(&1).key == type)) do
      nil ->
        %{name: type, summary: nil, description: nil}

      domain ->
        case Qory.template(Qory.current(), template_module(domain)) do
          %{type: ^type} = template -> Map.take(template, [:name, :summary, :description])
          _other -> %{name: domain.type_name(), summary: domain.type_line(), description: nil}
        end
    end
  end

  @doc """
  qory_workflows/2 is the workflows the stack of the template of the module `module` of the
  Qory harness lists at `commit` (Apiary.Harnesses.Qory.workflows/2), as the stored files
  have it: for what has no workspace, at the commit of `main`. Empty for a commit whose
  files are not kept or that has no such template. A workspace's marks read
  `qory_workflows/1`.
  """
  @spec qory_workflows(String.t() | nil, String.t()) :: [String.t()]
  def qory_workflows(commit, module) do
    case Qory.template(commit, module) do
      %{stack: stack} -> Qory.workflows(commit, stack)
      nil -> []
    end
  end

  @doc """
  qory_workflows/1 is, given the harness as Apiary.Stacks.Sources.chosen/1 returns it, the
  workflows the stack of a workspace on the Qory harness lists, at the version the choice
  has: the stack its runs compose. With no row that is `Workspace.qory_stack/1`, and `core`
  lists none. With a row, it is the stack of the row's document, which a harness the
  organisation shares sets for every workspace. A stack the harness does not export
  lists none.
  """
  @spec qory_workflows(%{choice: :qory, stack: String.t() | nil}) :: [String.t()]
  def qory_workflows(%{choice: :qory, stack: stack} = chosen) when is_binary(stack),
    do: Qory.workflows(Qory.chosen_commit(chosen), stack)

  def qory_workflows(%{choice: :qory}), do: []

  @doc """
  qory_workflow_levels/1 is the access level each workflow of `qory_workflows/1` declares
  (Apiary.Harnesses.Reader.workflow_access/2), by name, given the harness as
  Apiary.Stacks.Sources.chosen/1 returns it.
  """
  @spec qory_workflow_levels(%{choice: :qory, stack: String.t() | nil}) ::
          %{String.t() => :read | :write_no_push | :write}
  def qory_workflow_levels(%{choice: :qory, stack: stack} = chosen) when is_binary(stack),
    do: Qory.workflow_levels(Qory.chosen_commit(chosen), stack)

  def qory_workflow_levels(%{choice: :qory}), do: %{}

  @doc """
  qory_workflow_names/1 is the name each workflow of `qory_workflows/1` gives
  (Apiary.Harnesses.Reader.workflow_names/1), by id, given the harness as
  Apiary.Stacks.Sources.chosen/1 returns it.
  """
  @spec qory_workflow_names(%{choice: :qory, stack: String.t() | nil}) ::
          %{String.t() => String.t()}
  def qory_workflow_names(%{choice: :qory, stack: stack} = chosen) when is_binary(stack),
    do: Qory.workflow_names(Qory.chosen_commit(chosen), stack)

  def qory_workflow_names(%{choice: :qory}), do: %{}

  @doc """
  validate/1 checks `document` against the schema (`priv/schemas/process/v1.schema.json`)
  and the rules it cannot say, below. A `qory.process/v2` document is checked against
  `process_v2` of qory's schema of a factory's `process.yaml`
  (`priv/contract/harness/v1/process.schema.json`), then each of its processes as a v1
  document with the document's `tracks` and its machine type, by the same schema and
  rules; a refusal in a process's stages has its place under `#/processes/<index>`. The
  rules: every stage id and every stage name once, the stage of each workflow entry's
  `return` the entry's stage or one before it, and in a loop the entry's stage, no output
  of a type that Qory Apiary alone writes, every track id once, each track a gate offers
  declared, the input of each condition an output of an earlier stage, the track of each condition one that an earlier gate offers, one condition on an item, `when` or
  `unless`, and one machine type and access levels that one run can have
  (`shared_access/2`) in a stage with `shared_run: true`, with the access levels the
  workflows declare in the harness,
  `levels` (`declared_access/1`), none by default; and, with `models`, the model choices
  of the workspace (`workspace_models/2`, Apiary.ModelChoices.shared_models/3), the
  model providers of each such stage (`shared_models/3`); with no `models`, the default,
  those are not checked. `:ok`, or `{:error, errors}` (`t:error/0`). Fields the schema does not list are kept. A
  workflow the harness does not declare is no error here (`placement_check/3`).
  """
  @spec validate(
          term,
          %{String.t() => :read | :write_no_push | :write},
          map | nil
        ) :: :ok | {:error, [error]}
  def validate(document, levels \\ %{}, models \\ nil)

  def validate(%{"schema" => "qory.process/v2"} = document, levels, models) do
    cond do
      not Bounds.within?(document, @limits) ->
        {:error, [%{path: "#", error: :too_large, detail: Map.new(@limits)}]}

      true ->
        case JSV.validate(document, v2_root(), cast: false) do
          {:ok, _document} ->
            errors =
              for {process, index} <- Enum.with_index(document["processes"]),
                  v1 = as_v1(document, process),
                  {:error, errors} <- [validate_v1(v1, levels, models, process["access"])],
                  error <- errors,
                  uniq: true,
                  do: %{error | path: in_process(error.path, index)}

            if errors == [], do: :ok, else: {:error, errors}

          {:error, %JSV.ValidationError{errors: errors}} ->
            {:error, Enum.map(errors, &schema_error/1)}
        end
    end
  end

  def validate(document, levels, models) when is_map(document),
    do: validate_v1(document, levels, models, nil)

  def validate(_document, _levels, _models),
    do: {:error, [%{path: "#", error: :schema, detail: :type}]}

  # `access` is that of the process of a v2 document that `document` is (`as_v1/2`), nil
  # for none.
  defp validate_v1(document, levels, models, access) do
    cond do
      not Bounds.within?(document, @limits) ->
        {:error, [%{path: "#", error: :too_large, detail: Map.new(@limits)}]}

      true ->
        case JSV.validate(document, root(), cast: false) do
          {:ok, _document} ->
            case duplicates(document["stages"]) ++
                   returns_not_earlier(document["stages"]) ++
                   returns_in_loop(document["stages"]) ++
                   track_errors(document) ++
                   output_errors(document["stages"]) ++
                   condition_errors(document["stages"]) ++
                   shared_run_errors(document, levels, access) ++
                   shared_model_errors(document, models) do
              [] -> :ok
              errors -> {:error, errors}
            end

          {:error, %JSV.ValidationError{errors: errors}} ->
            {:error, Enum.map(errors, &schema_error/1)}
        end
    end
  end

  @doc false
  def root, do: Schema.file!(@schema)

  defp v2_root, do: Schema.file!(@file_schema, &v2_schema/1)

  # The schema of a v2 document in qory's file, `$defs/process_v2`, with the file's
  # definitions.
  defp v2_schema(schema) do
    schema = Schema.code_point_lengths(schema)
    Map.merge(schema["$defs"]["process_v2"], Map.take(schema, ["$schema", "$id", "$defs"]))
  end

  # `process`, a process of the v2 `document`, as a v1 document: its stages, the
  # document's tracks, and its machine type, else the document's.
  defp as_v1(document, process) do
    %{"schema" => "qory.process/v1", "stages" => process["stages"]}
    |> put_present("tracks", document["tracks"])
    |> put_present("machine", process["machine"] || document["machine"])
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp in_process("#/stages" <> rest, index), do: "#/processes/#{index}/stages" <> rest
  defp in_process(path, _index), do: path

  defp schema_error(%JSV.Validator.Error{kind: kind, data_path: path}),
    do: %{path: JSV.ErrorFormatter.format_data_path(path), error: :schema, detail: kind}

  defp duplicates(stages) do
    stages
    |> Enum.with_index()
    |> Enum.reduce({[], MapSet.new(), MapSet.new()}, fn {stage, index}, {errors, ids, names} ->
      name = stage["name"] |> String.trim() |> String.downcase()

      errors =
        errors
        |> add_if(stage["id"] in ids, "#/stages/#{index}/id", :duplicate_stage_id)
        |> add_if(name in names, "#/stages/#{index}/name", :duplicate_stage_name)

      {errors, MapSet.put(ids, stage["id"]), MapSet.put(names, name)}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # The return key of each workflow entry (choice 10) is set to a stage before the
  # entry's stage, or to the entry's stage. A key in a loop's body is read by
  # `returns_in_loop/1`.
  defp returns_not_earlier(stages) do
    for {stage, index} <- Enum.with_index(stages),
        earlier = MapSet.new(Enum.take(stages, index + 1), & &1["id"]),
        {%{"return" => %{"stage" => stage_id}}, at} <- Enum.with_index(stage["sequence"] || []),
        not MapSet.member?(earlier, stage_id),
        do: %{
          path: "#/stages/#{index}/sequence/#{at}/return/stage",
          error: :return_not_earlier,
          detail: nil
        }
  end

  # The return key of a workflow entry in a loop's body is set to the entry's stage: a
  # run in a loop that asks to go back starts its stage again, and no other stage.
  defp returns_in_loop(stages) do
    for {stage, index} <- Enum.with_index(stages),
        {%{"loop" => %{"body" => body}}, at} <- Enum.with_index(stage["sequence"] || []),
        {%{"return" => %{"stage" => stage_id}}, j} <- Enum.with_index(body),
        stage_id != stage["id"],
        do: %{
          path: "#/stages/#{index}/sequence/#{at}/loop/body/#{j}/return/stage",
          error: :return_in_loop_other_stage,
          detail: nil
        }
  end

  # The refusals of tracks: a track id declared twice (`:duplicate_track_id`), a gate that
  # offers a track the document does not declare (`:gate_track`), and tracks on a gate of kind
  # none (`:gate_none_tracks`).
  defp track_errors(document) do
    declared = for %{"id" => id} <- document["tracks"] || [], do: id

    duplicates =
      declared
      |> Enum.with_index()
      |> Enum.reduce({[], MapSet.new()}, fn {id, index}, {errors, seen} ->
        errors =
          if id in seen,
            do: [%{path: "#/tracks/#{index}/id", error: :duplicate_track_id, detail: id} | errors],
            else: errors

        {errors, MapSet.put(seen, id)}
      end)
      |> elem(0)
      |> Enum.reverse()

    offered =
      for {stage, index} <- Enum.with_index(document["stages"]),
          {id, j} <- Enum.with_index(stage["gate"]["tracks"] || []),
          id not in declared,
          do: %{path: "#/stages/#{index}/gate/tracks/#{j}", error: :gate_track, detail: id}

    none =
      for {%{"gate" => %{"kind" => "none", "tracks" => [_ | _]}}, index} <-
            Enum.with_index(document["stages"]),
          do: %{path: "#/stages/#{index}/gate/tracks", error: :gate_none_tracks, detail: nil}

    duplicates ++ offered ++ none
  end

  # The outputs of a type that Qory Apiary alone writes (`Type.input_only/0`).
  defp output_errors(stages) do
    for {stage, index} <- Enum.with_index(stages),
        {%{"type" => type}, k} <- Enum.with_index(stage["outputs"] || []),
        type in Type.input_only(),
        do: %{
          path: "#/stages/#{index}/outputs/#{k}/type",
          error: :output_not_allowed,
          detail: type
        }
  end

  # The entries of a stage with `shared_run: true` that one run cannot take, those in a
  # loop's body included, each at its place: the first entry whose access level, with
  # the levels of the entries before it, is a mix that one run cannot have
  # (`access_differs/2`), and the first entry whose machine type differs from the first
  # entry's. An entry's access level is the lowest of its `access`, the process's
  # `access` and its workflow's level in `levels` (`shared_access/2`); its machine type
  # is its `machine`, else the document's, else `default`, as the stage runner reads it.
  defp shared_run_errors(document, levels, access) do
    stages = run_stages(%{"access" => access, "stages" => document["stages"]})

    for {stage, index} <- Enum.with_index(stages),
        shared_run?(stage),
        [_first | _rest] = entries <- [shared_entries(stage, "#/stages/#{index}")],
        kind <- [:access, :machine],
        {path, detail} <- [shared_differs(kind, entries, document, levels)],
        do: %{path: path, error: :shared_run_differs, detail: detail}
  end

  defp shared_differs(:access, entries, _document, levels), do: access_differs(entries, levels)

  defp shared_differs(:machine, [{first, _path} | rest], document, _levels) do
    value = machine(first, document)

    case Enum.find(rest, &(machine(elem(&1, 0), document) != value)) do
      nil -> nil
      {_entry, path} -> {path, :machine}
    end
  end

  # The stages with `shared_run: true` whose model choices in `models` do not fit one run
  # (`shared_models/3`), each at its place; none without `models`.
  defp shared_model_errors(_document, nil), do: []

  defp shared_model_errors(document, models) do
    for {stage, index} <- Enum.with_index(document["stages"]),
        shared_run?(stage),
        {:error, detail} <- [shared_models(stage, models)],
        do: %{path: "#/stages/#{index}", error: elem(detail, 0), detail: detail}
  end

  @doc """
  shared_models/3 checks that the model choices of the workflows of `stage`, a stage with
  `shared_run: true`, fit the one run its workflow entries run as. `models` is
  Apiary.ModelChoices.shared_models/3 or Apiary.ModelChoices.default_models/1:
  `choices`, each workflow's resolution by its name (Apiary.ModelChoices.Resolution.resolve/1),
  with `default` for a workflow not listed; and `providers`, the name and the catalogue
  description of each provider those use, by row id, with its key group (`group`).
  `start_ids` are the providers the stage's runs can start on: nil for those of the
  stage's first workflow's choice, its provider and then its fallbacks' providers; a
  continuation passes the provider of the session that paused.

  `{:error, {:too_many_providers, count, names}}` where the workflows' choices and their
  fallbacks use more than 6 key groups (Apiary.ModelKeys.Group), `count` of them,
  `names` those of the first provider of each, in the order the workflows first use
  them: one run takes keys of at most 6, and at least one of each key group. Providers of
  one key group count as one: they are one key list in the run. Else
  `{:error, {:model_choice_missing, workflow, runtime, provider}}` for the first workflow
  with no model choice (`:none`) whose runtime, the catalogue's default
  (Apiary.ModelChoices.default_runtime/0, its title as `runtime`), cannot use one of
  `start_ids` (`Apiary.Kinds.Providers.api/2`), with that provider's name: such a session
  joins the default model provider credential's group and cannot use the machine's local
  model provider credential. Else, where a run is given its providers' keys
  (Apiary.Runs.ProviderCredential.applies?/0), `{:error, {:session_key_missing, kind,
  ...}}` for the first workflow whose session would have no key in the run
  (`session_key_missing/3`):

    * `{:session_key_missing, :machine, first}` where `first`, the first workflow, has
      no model choice (`:none`) and a later workflow's choice is on a provider: the run's
      first session runs on the machine's local model provider credential, so the run is
      given no key;
    * `{:session_key_missing, :no_key, workflow, provider}` for a workflow after the
      first whose choice's provider has no model key, nor another provider of its key
      group, and no provider of its later steps (`choice_providers/1`) has one either;
    * `{:session_key_missing, :other_api, workflow, api, provider, earlier}` for a
      workflow whose choice is on the provider of an earlier workflow's choice, `earlier`,
      the first workflow included, while the runtimes of the two choices use different
      APIs of that provider (`format`, `endpoint` and `auth` of
      `Apiary.Kinds.Providers.api/2`): one run keeps one API of each provider. `api` is
      the title of the format of `earlier`'s API (`api_title/1`).

  A later workflow with no model choice (`:none`), which runs on the default runtime, is
  never such a fault. Else `:ok`. The providers are checked first: with more than 6, no claim can give
  each session a key, whatever the choices. The save checks it (`validate/3`), and the
  claim checks it again (Apiary.Stages.shared_models/1), as a choice, a provider, its
  keys or the harness can change after the save.
  """
  @spec shared_models(map, map, [Ecto.UUID.t()] | nil) ::
          :ok
          | {:error,
             {:too_many_providers, pos_integer, [String.t()]}
             | {:model_choice_missing, String.t(), String.t(), String.t()}
             | {:session_key_missing, :machine, String.t()}
             | {:session_key_missing, :no_key, String.t(), String.t()}
             | {:session_key_missing, :other_api, String.t(), String.t(), String.t(), String.t()}}
  def shared_models(stage, %{} = models, start_ids \\ nil) when is_map(stage) do
    workflows =
      stage |> shared_entries("#") |> Enum.map(&elem(&1, 0)["workflow"]) |> Enum.uniq()

    choices = Map.new(workflows, &{&1, model_choice(models, &1)})

    # Every provider a choice, its default step under a workflow's override, or one of
    # their fallbacks uses counts, by the step's provider.
    used =
      workflows
      |> Enum.flat_map(&choice_providers(Map.fetch!(choices, &1)))
      |> Enum.uniq()
      |> Enum.uniq_by(&group_of(models, &1))

    start_ids = start_ids || choice_providers(Map.get(choices, List.first(workflows)))

    cond do
      length(used) > 6 ->
        {:error, {:too_many_providers, length(used), Enum.map(used, &provider_name(models, &1))}}

      fault = missing_choice(workflows, choices, start_ids, models) ->
        {:error, fault}

      fault =
          Apiary.Runs.ProviderCredential.applies?() &&
            session_key_missing(workflows, choices, models) ->
        {:error, fault}

      true ->
        :ok
    end
  end

  # The key group of the provider `id`, as `models` has it; the provider alone for an id
  # that `models` has no entry for: each provider in `models` has its group.
  defp group_of(models, id) do
    case Map.get(Map.get(models, :providers, %{}), id) do
      %{group: [_ | _] = group} -> group
      _alone -> [id]
    end
  end

  defp model_choice(models, workflow),
    do: Map.get(Map.get(models, :choices, %{}), workflow, Map.get(models, :default, :none))

  # The providers of a resolved choice: its provider, then, under a workflow's override,
  # its default step's, then the fallbacks' providers, in the order the claim walks them.
  defp choice_providers({:ok, %{connection_id: id, fallbacks: fallbacks} = resolved}) do
    default = Map.get(resolved, :default)
    later = if default, do: [default.connection_id | default.fallbacks], else: fallbacks

    Enum.uniq([id | Enum.map(later, &step_provider/1)])
  end

  defp choice_providers(_none_or_gone), do: []

  defp step_provider(id) when is_binary(id), do: id
  defp step_provider(%{connection_id: id}), do: id

  # The first workflow with no model choice whose default runtime cannot use a provider of
  # `start_ids`, with that provider. A start provider that is gone, or whose description
  # cannot be read, is no fault here: the claim ends such a run `provider_gone`.
  #
  # A start provider counts whatever the runtime of the step that starts on it: the save
  # of a choice refuses a fallback whose runtime cannot use its provider
  # (`Apiary.ModelChoices.put_choice/4`), and the claim passes over a step that no longer
  # forms.
  defp missing_choice(workflows, choices, start_ids, models) do
    runtime = Apiary.ModelChoices.default_runtime()

    Enum.find_value(workflows, fn workflow ->
      if Map.fetch!(choices, workflow) == :none do
        Enum.find_value(start_ids, fn id ->
          with %{description: {:ok, description}, name: name} <-
                 Map.get(Map.get(models, :providers, %{}), id),
               {:error, _refusal} <- Apiary.Kinds.Providers.api(description, runtime) do
            {:model_choice_missing, workflow, runtime.title, name}
          else
            _usable -> nil
          end
        end)
      end
    end)
  end

  # The first workflow whose session would have no key in the run: the first workflow
  # where it has no model choice and a later workflow's choice is on a provider
  # (`:machine`); else one after the first whose providers have no model key (`:no_key`),
  # else one on the key group of an earlier workflow's choice's provider with another API
  # of it (`:other_api`), in workflow order. A provider that is gone, or whose description
  # cannot be read, is no fault here: the claim ends such a run `provider_gone`. A
  # runtime that is no longer in the catalogue, or that its provider no longer serves, is
  # none either: the claim gives such a session the run's `run_settings`.
  defp session_key_missing([first | later] = workflows, choices, models) do
    if Map.fetch!(choices, first) == :none and
         Enum.any?(later, &match?({:ok, %{connection_id: _}}, Map.fetch!(choices, &1))),
       do: {:session_key_missing, :machine, first},
       else: session_key_walk(workflows, choices, models)
  end

  defp session_key_missing([], _choices, _models), do: nil

  defp session_key_walk(workflows, choices, models) do
    providers = Map.get(models, :providers, %{})

    workflows
    |> Enum.with_index()
    |> Enum.reduce_while(%{}, fn {workflow, index}, used ->
      choice = Map.fetch!(choices, workflow)

      case {no_key(index, choice, providers), choice_api(choice, providers)} do
        {%{name: name}, _api} ->
          {:halt, {:fault, {:session_key_missing, :no_key, workflow, name}}}

        {nil, {id, api}} ->
          group = group_of(models, id)

          case Map.get(used, group) do
            nil ->
              {:cont, Map.put(used, group, {workflow, api})}

            {earlier, earlier_api} ->
              if same_api?(api, earlier_api),
                do: {:cont, used},
                else:
                  {:halt,
                   {:fault,
                    {:session_key_missing, :other_api, workflow, api_title(earlier_api),
                     providers[id].name, earlier}}}
          end

        {nil, nil} ->
          {:cont, used}
      end
    end)
    |> case do
      {:fault, fault} -> fault
      _used -> nil
    end
  end

  # The choice's provider, for a workflow after the first, where it is there and has no
  # model key, and no provider of the choice's later steps that is there has one; else
  # nil. The first workflow's session is the run's: its claim ends `key_gone`.
  defp no_key(0, _choice, _providers), do: nil

  defp no_key(_index, {:ok, %{connection_id: id}} = choice, providers) do
    with %{keyed: false} = provider <- Map.get(providers, id),
         false <- Enum.any?(choice_providers(choice), &match?(%{keyed: true}, providers[&1])) do
      provider
    else
      _keyed_or_gone -> nil
    end
  end

  defp no_key(_index, _none_or_gone, _providers), do: nil

  # The choice's provider and the API of it that the choice's runtime uses
  # (`Apiary.Kinds.Providers.api/2`); nil for no choice, or where the provider, its
  # description, the runtime or that API is not there.
  defp choice_api({:ok, %{connection_id: id, runtime: name}}, providers) do
    with %{description: {:ok, description}} <- Map.get(providers, id),
         {:ok, runtime} <- Apiary.ModelChoices.runtime(name),
         {:ok, api} <- Apiary.Kinds.Providers.api(description, runtime) do
      {id, api}
    else
      _none -> nil
    end
  end

  defp choice_api(_none_or_gone, _providers), do: nil

  # Whether two APIs of a provider are one API for a run's keys, as the claim compares
  # them (`Apiary.Dispatches.RunSettings`).
  defp same_api?(api, other),
    do: Map.take(api, ~w(format endpoint auth)) == Map.take(other, ~w(format endpoint auth))

  @doc false
  # api_title/1 is the title of the format of `api`, an API of a provider's description,
  # as a refusal shows it; the format itself for a format with no title here.
  @spec api_title(map) :: String.t()
  def api_title(%{"format" => "anthropic-messages"}), do: "Anthropic Messages"
  def api_title(%{"format" => "openai-responses"}), do: "OpenAI Responses"
  def api_title(%{"format" => "openai-chat"}), do: "OpenAI Chat Completions"
  def api_title(%{"format" => "gemini"}), do: "Gemini"
  def api_title(%{"format" => format}), do: format

  defp provider_name(models, id) do
    case Map.get(Map.get(models, :providers, %{}), id) do
      %{name: name} -> name
      nil -> id
    end
  end

  @doc """
  workspace_models/2 is the model choices that the save of `document` checks for
  `workspace` (`validate/3`): those of the workflows of its stages with `shared_run:
  true`, at the workspace's levels 4 to 6, with no target
  (Apiary.ModelChoices.shared_models/3). Nil for a document with no such stage. Read
  without a lock.
  """
  @spec workspace_models(%Workspace{}, term) :: map | nil
  def workspace_models(%Workspace{} = workspace, %{} = document) do
    workflows =
      for stage <- stages(document),
          is_map(stage) and shared_run?(stage),
          entry <- shared_entries_of(stage),
          is_binary(entry["workflow"]),
          uniq: true,
          do: entry["workflow"]

    if workflows != [], do: Apiary.ModelChoices.shared_models(workspace, nil, workflows)
  end

  def workspace_models(_workspace, _document), do: nil

  defp shared_entries_of(%{"sequence" => sequence}) when is_list(sequence),
    do: Enum.flat_map(sequence, &entries_of/1)

  defp shared_entries_of(_stage), do: []

  defp entries_of(%{"loop" => %{"body" => body}}) when is_list(body), do: body
  defp entries_of(%{} = entry), do: [entry]
  defp entries_of(_entry), do: []

  @doc """
  shared_access/2 checks that the workflow entries of `stage`, a stage with `shared_run:
  true` as a run takes it (`run_stage/2`), those in a loop's body included, have access
  levels that one run can have: one level, or `read` entries beside entries of one other
  level, `write-no-push` or `write`. An entry's level is the lower of its `access` and
  the level its workflow has in `levels`, from lowest to highest `read`, `write-no-push`
  and `write`: at a save the levels the workspace's harness declares
  (`declared_access/1`), at the claim the levels the run's harness resolves, as the
  run's credential takes them. An entry with no `access` takes the workflow's level, and
  a workflow with no level in `levels` is lowered by its entry's `access` alone. Every
  other mix is refused: `write-no-push` beside `write`, with or without `read`. `:ok`,
  or `{:error, detail}` for the first entry that makes such a mix with the entries
  before it, with the detail of `:shared_run_differs` (`validate/2`), its difference
  from the first entry. The save checks it, and the claim checks it again, as the run's
  harness can resolve other levels than the workspace's harness declared at the save.
  """
  @spec shared_access(map, %{String.t() => :read | :write_no_push | :write}) ::
          :ok | {:error, :access | {:access, String.t(), String.t(), String.t()}}
  def shared_access(stage, levels) when is_map(stage) and is_map(levels) do
    case access_differs(shared_entries(stage, "#"), levels) do
      nil -> :ok
      {_path, detail} -> {:error, detail}
    end
  end

  @doc """
  shared_level/2 is the highest access level of the workflow entries of `stage`, a stage
  with `shared_run: true`, those in a loop's body included, each the lower of its
  `access` and its workflow's level in `levels`, as `shared_access/2` compares them. The
  access of the stage's run comes from this level, so that a `write` entry beside `read`
  entries can push. Nil for a stage with no entry.
  """
  @spec shared_level(map, %{String.t() => :read | :write_no_push | :write}) ::
          :read | :write_no_push | :write | nil
  def shared_level(stage, levels) when is_map(stage) and is_map(levels) do
    case shared_entries(stage, "#") do
      [] ->
        nil

      entries ->
        entries |> Enum.map(&effective_access(elem(&1, 0), levels)) |> Enum.max_by(&level_rank/1)
    end
  end

  @doc """
  joins_run?/3 is whether `entry`, a workflow entry of `stage`, only runs after another
  entry in one run: `stage` has `shared_run: true`, and `entry` has the access level `read`
  (`shared_access/2`, with `levels`) while another of its entries has a higher one. Such a
  session reads what an earlier session of its run left, so a run does not start at it.
  """
  @spec joins_run?(map, map, %{String.t() => :read | :write_no_push | :write}) :: boolean
  def joins_run?(stage, entry, levels) do
    shared_run?(stage) and effective_access(entry, levels) == :read and
      shared_level(stage, levels) != :read
  end

  # The first of `entries` (`{entry, path}`, in their order) whose access level, with the
  # levels of the entries before it, is a mix that one run cannot have
  # (`shared_levels?/1`): `{path, detail}`, with the detail of its difference from the
  # first entry. Nil where every entry fits.
  defp access_differs([{first, _path} | _rest] = entries, levels) do
    entries
    |> Enum.reduce_while(MapSet.new(), fn {entry, path}, seen ->
      seen = MapSet.put(seen, effective_access(entry, levels))

      if shared_levels?(seen),
        do: {:cont, seen},
        else: {:halt, {path, detail(entries, first, entry, levels)}}
    end)
    |> case do
      {_path, _detail} = differs -> differs
      _fits -> nil
    end
  end

  defp access_differs([], _levels), do: nil

  # Whether one run can have the access levels in `levels`, a set: one level, or `read`
  # beside one other level.
  defp shared_levels?(levels),
    do: MapSet.size(levels) == 1 or (MapSet.size(levels) == 2 and MapSet.member?(levels, :read))

  # The detail of the mix that `entry` makes with the entries before it, `first` the
  # stage's first entry: `{:access, workflow, level, advised}` for the first of `entry`
  # and `first` whose workflow's level in the harness, `level`, lowers its entry's, where
  # a level `advised` for that workflow in the harness lets every entry of `entries` share
  # one run (`advised_level/3`); else `:access`.
  defp detail(entries, first, entry, levels) do
    [entry, first]
    |> Enum.filter(&harness_lowered?(&1, levels))
    |> Enum.find_value(:access, &access_detail(entries, &1, levels))
  end

  defp access_detail(entries, %{"workflow" => workflow} = entry, levels) do
    declared = Map.fetch!(levels, workflow)

    case advised_level(entries, entry, levels) do
      nil -> nil
      advised -> {:access, workflow, level_text(declared), level_text(advised)}
    end
  end

  # The highest level, no higher than the `access` of `entry`, other than the one its
  # workflow has in `levels`, at which that workflow lets every entry of `entries` share
  # one run; nil for none. The advice of a refusal names this level, so it never names a
  # level that the rule refuses too.
  defp advised_level(entries, %{"workflow" => workflow} = entry, levels) do
    Enum.find([:write, :write_no_push, :read], fn level ->
      level != Map.fetch!(levels, workflow) and
        level_rank(level) <= level_rank(entry_access(entry)) and
        entries
        |> MapSet.new(&effective_access(elem(&1, 0), Map.put(levels, workflow, level)))
        |> shared_levels?()
    end)
  end

  defp harness_lowered?(%{"workflow" => workflow} = entry, levels) do
    case Map.fetch(levels, workflow) do
      {:ok, declared} -> level_rank(declared) < level_rank(entry_access(entry))
      :error -> false
    end
  end

  defp effective_access(%{"workflow" => workflow} = entry, levels) do
    Enum.min_by([entry_access(entry), Map.get(levels, workflow, :write)], &level_rank/1)
  end

  # The level an entry's `access` lowers to, `:write` for none.
  defp entry_access(%{"access" => "read"}), do: :read
  defp entry_access(%{"access" => "write-no-push"}), do: :write_no_push
  defp entry_access(_entry), do: :write

  defp level_rank(:read), do: 0
  defp level_rank(:write_no_push), do: 1
  defp level_rank(:write), do: 2

  defp shared_entries(stage, at) do
    stage["sequence"]
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"loop" => %{"body" => body}}, i} ->
        for {entry, j} <- Enum.with_index(body), do: {entry, "#{at}/sequence/#{i}/loop/body/#{j}"}

      {entry, i} ->
        [{entry, "#{at}/sequence/#{i}"}]
    end)
  end

  defp machine(entry, document), do: entry["machine"] || document["machine"] || "default"

  # The conditions that no earlier stage can meet, in the document's order: an `input` type
  # that is no output of an earlier stage (`:condition_input`), and a `track` that no earlier
  # gate offers (`:condition_track`). A condition sits in `when` or `unless` on a stage, an
  # input, an output, a workflow entry or a loop, those in a loop's body included. The first
  # stage has no earlier stage, so each of its conditions is refused.
  defp condition_errors(stages) do
    stages
    |> Enum.with_index()
    |> Enum.flat_map_reduce({MapSet.new(), MapSet.new()}, fn {stage, index},
                                                             {types, tracks} = earlier ->
      at = "#/stages/#{index}"

      entries =
        stage["sequence"]
        |> Enum.with_index()
        |> Enum.flat_map(fn
          {%{"loop" => %{"body" => body}} = loop, i} ->
            [{loop, "#{at}/sequence/#{i}", false}] ++
              for {entry, j} <- Enum.with_index(body),
                  do: {entry, "#{at}/sequence/#{i}/loop/body/#{j}", true}

          {entry, i} ->
            [{entry, "#{at}/sequence/#{i}", true}]
        end)

      inputs =
        for {input, k} <- Enum.with_index(stage["inputs"] || []),
            do: {input, "#{at}/inputs/#{k}", false}

      outputs =
        for {output, k} <- Enum.with_index(stage["outputs"] || []),
            do: {output, "#{at}/outputs/#{k}", false}

      errors =
        for {item, path, entry?} <- [{stage, at, false}] ++ inputs ++ entries ++ outputs,
            error <- item_errors(item, path, earlier, entry?),
            do: error

      made = for o <- stage["outputs"] || [], do: o["type"]
      {errors, {Enum.into(made, types), Enum.into(stage["gate"]["tracks"] || [], tracks)}}
    end)
    |> elem(0)
  end

  # An item holds one condition: `when` or `unless`, not both (`:condition_both`, at the
  # item's place). `entry?` is whether the item is a workflow entry by its place: an element
  # of a stage's sequence that is no loop, or of a loop's body; no key of the item decides it.
  defp item_errors(item, path, earlier, entry?) do
    both =
      if Map.has_key?(item, "when") and Map.has_key?(item, "unless"),
        do: [%{path: path, error: :condition_both, detail: nil}],
        else: []

    both ++
      for key <- ["when", "unless"],
          error <- condition_error(item[key], path <> "/" <> key, earlier, entry?),
          do: error
  end

  # `{input: T, changed: true}` compares a version with the runs of one workflow entry, so
  # only a workflow entry may have it (`:condition_changed_entry_only`, at `.../changed`),
  # after the refusal of its type (`:condition_input`).
  defp condition_error(%{"input" => type} = condition, path, {types, _tracks}, entry?) do
    input =
      if type in types,
        do: [],
        else: [%{path: path <> "/input", error: :condition_input, detail: type}]

    changed =
      if condition["changed"] == true and not entry?,
        do: [%{path: path <> "/changed", error: :condition_changed_entry_only, detail: nil}],
        else: []

    input ++ changed
  end

  defp condition_error(%{"track" => track}, path, {_types, tracks}, _entry?) do
    if track in tracks,
      do: [],
      else: [%{path: path <> "/track", error: :condition_track, detail: track}]
  end

  # `{feedback: new}` starts or passes over a run of a workflow entry, so only a workflow
  # entry may have it (`:condition_feedback_entry_only`, at `.../feedback`).
  defp condition_error(%{"feedback" => _new}, path, _earlier, false),
    do: [%{path: path <> "/feedback", error: :condition_feedback_entry_only, detail: nil}]

  defp condition_error(_condition, _path, _earlier, _entry?), do: []

  defp add_if(errors, true, path, error), do: [%{path: path, error: error, detail: nil} | errors]
  defp add_if(errors, false, _path, _error), do: errors

  @doc """
  shared_run?/1 is whether the workflow entries of `stage`, a stage of a process document,
  run as sessions of one run: its `shared_run`, false where the stage has none.
  """
  @spec shared_run?(map) :: boolean
  def shared_run?(%{"shared_run" => true}), do: true
  def shared_run?(_stage), do: false

  @doc """
  hands_over?/1 is whether `stage`, a stage of a process document, hands a work item's
  change over for people to review: its `hands_over`, false where the stage has none.
  """
  @spec hands_over?(term) :: boolean
  def hands_over?(%{"hands_over" => true}), do: true
  def hands_over?(_stage), do: false

  @doc """
  handed_over?/2 is whether a work item in the stage `stage_id` of `version`, a process
  version or its document, is handed over for review: true when the stage is the first
  stage with `hands_over: true` (`hands_over?/1`) or comes after it in the stages of its
  process (`process_of/2`). False for a nil `stage_id`, a stage the document does not
  have, and a process with no stage marked.
  """
  @spec handed_over?(Version.t() | map, String.t() | nil) :: boolean
  def handed_over?(document, stage_id) when is_binary(stage_id) do
    case process_of(document, stage_id) do
      %{"stages" => stages} ->
        at = Enum.find_index(stages, &match?(%{"id" => ^stage_id}, &1))
        mark = Enum.find_index(stages, &hands_over?/1)
        is_integer(mark) and at >= mark

      nil ->
        false
    end
  end

  def handed_over?(_document, _stage_id), do: false

  @doc """
  new_stage_id/0 is a fresh stage id: `st_` and 10 random Crockford base32 characters,
  50 random bits. A stage keeps its id for good.
  """
  @spec new_stage_id() :: String.t()
  def new_stage_id do
    <<bits::50, _rest::6>> = :crypto.strong_rand_bytes(7)
    "st_" <> for(<<(chunk::5 <- <<bits::50>>)>>, into: "", do: <<Enum.at(@alphabet, chunk)>>)
  end

  @doc """
  new_process_id/0 is a fresh process id: `pr_` and 10 random Crockford base32
  characters, 50 random bits, for a process added on the Workflows canvas. A process keeps
  its id for good.
  """
  @spec new_process_id() :: String.t()
  def new_process_id do
    <<bits::50, _rest::6>> = :crypto.strong_rand_bytes(7)
    "pr_" <> for(<<(chunk::5 <- <<bits::50>>)>>, into: "", do: <<Enum.at(@alphabet, chunk)>>)
  end

  @doc """
  process_id/2 is the id of the process of `version` that has the stage `stage_id`, as a
  run's documents give it (`process.id`): the process's `id` in a `qory.process/v2`
  document, nil where no process has the stage, and the workspace's process id
  (`process_id/1`) in a `qory.process/v1` document, whose one process has none.
  """
  @spec process_id(Version.t(), String.t()) :: String.t() | nil
  def process_id(%Version{document: %{"schema" => "qory.process/v2"}} = version, stage_id),
    do: process_of(version, stage_id)["id"]

  def process_id(%Version{} = version, _stage_id), do: process_id(version.workspace_id)

  @doc """
  process_id/1 is the id of the process of a `qory.process/v1` document of the workspace
  `workspace_id`: `pr_` and 10 Crockford base32 characters, the first 50 bits of the
  SHA-256 of the workspace's id, so every v1 version of the workspace's process has it.
  """
  # shortcut: a stored v1 document has no process id, so its one process gets this id;
  # replace when stored v1 documents are given a process id.
  @spec process_id(Ecto.UUID.t()) :: String.t()
  def process_id(workspace_id) when is_binary(workspace_id), do: hashed_id("pr_", workspace_id)

  defp hashed_id(prefix, data) do
    <<bits::50, _rest::bitstring>> = :crypto.hash(:sha256, data)
    prefix <> for(<<(chunk::5 <- <<bits::50>>)>>, into: "", do: <<Enum.at(@alphabet, chunk)>>)
  end

  @doc """
  description_limit/0 is the most code points of a stage's `description`, the schema's
  `maxLength`.
  """
  @spec description_limit() :: pos_integer
  def description_limit, do: @description_limit

  @doc """
  description/1 is `text` as a stage's `description`: each CRLF and each lone CR as LF,
  no white space at the start or the end, and at most `description_limit/0` code points,
  of whole graphemes. JSON Schema and JSV count `maxLength` in code points, so the text
  fits the schema's `maxLength`. A first grapheme over the limit leaves the empty text.
  The cut stops at the first grapheme over the limit.
  """
  @spec description(String.t()) :: String.t()
  def description(text) when is_binary(text) do
    text = text |> with_line_breaks() |> String.trim_leading()

    text
    |> binary_part(0, description_bytes(text, @description_limit, 0))
    |> String.trim_trailing()
  end

  # The bytes of `text`'s first graphemes that together have at most `left` code points.
  defp description_bytes(text, left, bytes) do
    case String.next_grapheme(text) do
      {grapheme, rest} ->
        size = length(String.codepoints(grapheme))

        if size > left,
          do: bytes,
          else: description_bytes(rest, left - size, bytes + byte_size(grapheme))

      nil ->
        bytes
    end
  end

  @doc """
  with_description_line_breaks/1 is `document` with each CRLF and each lone CR in a stage's
  `description` as LF, and the description without leading or trailing white space, as the
  stage form saves it; a stage with a blank description has no `description` key. Every
  other value is as it is. For a process read from a template file, whose double-quoted
  YAML may write `\\r`.
  """
  @spec with_description_line_breaks(term) :: term
  def with_description_line_breaks(%{"processes" => processes} = document)
      when is_list(processes),
      do: %{document | "processes" => Enum.map(processes, &with_description_line_breaks/1)}

  def with_description_line_breaks(%{"stages" => stages} = document) when is_list(stages) do
    stages =
      Enum.map(stages, fn
        %{"description" => text} = stage when is_binary(text) ->
          case text |> with_line_breaks() |> String.trim() do
            "" -> Map.delete(stage, "description")
            text -> %{stage | "description" => text}
          end

        stage ->
          stage
      end)

    %{document | "stages" => stages}
  end

  def with_description_line_breaks(document), do: document

  defp with_line_breaks(text), do: String.replace(text, ~r/\r\n?/, "\n")

  @doc """
  processes/1 is the processes of `document`, or of a version's document, in the order of
  the file, which is their rank: the `processes` of a `qory.process/v2` document, and a
  `qory.process/v1` document as one process that starts at take in, with its stages and
  no id.
  """
  @spec processes(document | Version.t()) :: [map]
  def processes(%Version{document: document}), do: processes(document)
  def processes(%{"processes" => processes}), do: processes

  def processes(%{"stages" => stages}),
    do: [%{"start" => %{"take_in" => true}, "stages" => stages}]

  def processes(_document), do: []

  @doc """
  v2?/1 says whether `document`, or a version's document, is a `qory.process/v2` document.
  """
  @spec v2?(document | Version.t()) :: boolean
  def v2?(%Version{document: document}), do: v2?(document)
  def v2?(%{"schema" => "qory.process/v2", "processes" => processes}), do: is_list(processes)
  def v2?(_document), do: false

  @doc """
  take_in?/1 says whether `process`, a process of `processes/1`, starts at take in.
  """
  @spec take_in?(map) :: boolean
  def take_in?(%{"start" => %{"take_in" => true}}), do: true
  def take_in?(_process), do: false

  @doc """
  take_in_process/1 is the process of `document`, or of a version's document, that starts
  at take in (`take_in?/1`), else its first process; nil for a document with none.
  """
  @spec take_in_process(document | Version.t() | nil) :: map | nil
  def take_in_process(document) do
    processes = processes(document)
    Enum.find(processes, &take_in?/1) || List.first(processes)
  end

  @doc """
  stages/1 is every stage of `document`, or of a version's document: the stages of each
  process (`processes/1`), in the order of the file.
  """
  @spec stages(document | Version.t()) :: [map]
  def stages(document) do
    for %{"stages" => stages} <- processes(document), %{} = stage <- stages, do: stage
  end

  @doc """
  process_of/2 is the process of `document`, or of a version's document, that has the
  stage `stage_id` (`processes/1`), nil for none.
  """
  @spec process_of(document | Version.t(), String.t() | nil) :: map | nil
  def process_of(document, stage_id) do
    Enum.find(processes(document), fn process ->
      Enum.any?(List.wrap(process["stages"]), &match?(%{"id" => ^stage_id}, &1))
    end)
  end

  @doc false
  # not_startable/0 is the event kinds of the integration contract that start no run: a
  # review comment from outside (a member acts on it), a failed base, which holds runs,
  # checks that passed, which a run reads, and a link from a ticket to a change request,
  # which is evidence for linking the two.
  @spec not_startable() :: [String.t()]
  def not_startable,
    do: ~w(change.review_commented change.base_failed change.checks_passed ticket.change_linked)

  @doc false
  # kind_labels/1 is the label of each event kind that an adapter of the workspace's
  # collections declares (`event_kinds` of its description), by kind: the collections not
  # ended, of a connection in use, oldest first. Where two adapters label a kind, the
  # first one's label stands.
  @spec kind_labels(%Workspace{}) :: %{String.t() => String.t()}
  def kind_labels(%Workspace{id: id}) do
    Repo.all(
      from c in Apiary.Adapters.Collection,
        join: k in Apiary.Adapters.Connection,
        on: k.id == c.connection_id,
        join: n in Apiary.Nodes.Node,
        on: n.id == c.adapter_id,
        where: c.workspace_id == ^id and is_nil(c.ended_at),
        where: k.state == :connected and is_nil(k.ended_at),
        where: is_nil(n.deleted_at),
        order_by: [asc: c.inserted_at, asc: c.id],
        select: n.event_kinds
    )
    |> Enum.concat()
    |> Enum.reduce(%{}, fn
      %{"kind" => kind, "label" => label}, labels when is_binary(label) ->
        Map.put_new(labels, kind, label)

      _item, labels ->
        labels
    end)
  end

  @doc """
  start_entries/1 is the processes of a `qory.process/v2` document, or of a version's,
  that start on a work item besides at take in, each as an entry whose start the stage
  runner orders: `"id"`, the
  process's id; `"name"`; `"when"`, its `event` start, else its `feedback` start, none
  for neither; `"member"`, whether a member may start it from the "..." menu; `"stage"`,
  the id of its first stage; `"workflow"`, the first workflow of that stage, which the
  start's first session runs, none for a stage with no workflow; `"access"`, the level that
  the document gives the entry of that workflow (`document_access/2`), none where it lowers
  nothing; `"round_limit"`, 2 where the process has none; and `"machine"`, `"start"` and
  `"then"` as the file has them.
  From that session on, the stage runner runs the process's stages on its own row. Nil
  for a `qory.process/v1` document, which starts at take in alone.
  """
  @spec start_entries(document | Version.t()) :: [map] | nil
  def start_entries(%Version{document: document}), do: start_entries(document)

  def start_entries(%{"schema" => "qory.process/v2"} = document) do
    for %{"id" => id, "stages" => [_first | _rest]} = process <- processes(document),
        not take_in?(process) do
      start = process["start"] || %{}
      [stage | _rest] = run_stages(process)
      entry = stage |> shared_entries_of() |> List.first()

      %{
        "id" => id,
        "name" => process["name"],
        "member" => start["member"] == true,
        "round_limit" => process["round_limit"] || 2,
        "start" => start,
        "stage" => stage["id"]
      }
      |> put_some("workflow", List.first(workflows(stage)))
      |> put_some("access", entry["access"])
      |> put_some("when", entry_when(start))
      |> put_some("machine", process["machine"])
      |> put_some("then", process["then"])
    end
  end

  def start_entries(_document), do: nil

  defp entry_when(%{"event" => kind}), do: %{"event" => kind}
  defp entry_when(%{"feedback" => "new"}), do: %{"feedback" => "new"}
  defp entry_when(_start), do: nil

  defp put_some(map, _key, nil), do: map
  defp put_some(map, key, value), do: Map.put(map, key, value)

  @doc """
  stage/2 is the stage with the id `stage_id` of `document`, or of a version's document,
  in any of its processes, nil for none.
  """
  @spec stage(document | Version.t(), String.t() | nil) :: map | nil
  def stage(document, stage_id), do: Enum.find(stages(document), &(&1["id"] == stage_id))

  @doc """
  run_stage/2 is `stage/2` as a run takes it: the `access` of each workflow entry is the
  level that the document gives it (`run_stages/1`).
  """
  @spec run_stage(document | Version.t(), String.t() | nil) :: map | nil
  def run_stage(document, stage_id) do
    case process_of(document, stage_id) do
      nil -> nil
      process -> Enum.find(run_stages(process), &(&1["id"] == stage_id))
    end
  end

  @doc """
  run_stages/1 is the stages of `process`, a process of `processes/1`, as a run takes them:
  the `access` of each workflow entry, those in a loop's body included, is the lower of the
  entry's and the process's (`document_access/2`).
  """
  @spec run_stages(map) :: [map]
  def run_stages(%{"access" => access, "stages" => stages})
      when access in ["read", "write-no-push"] do
    for stage <- stages do
      Map.replace_lazy(stage, "sequence", fn sequence ->
        Enum.map(sequence, &with_access(&1, access))
      end)
    end
  end

  def run_stages(process), do: process["stages"] || []

  defp with_access(%{"loop" => %{"body" => body} = loop} = item, access),
    do: %{item | "loop" => %{loop | "body" => Enum.map(body, &with_access(&1, access))}}

  defp with_access(entry, access),
    do: Map.put(entry, "access", document_access(entry, access))

  @doc """
  document_access/2 is the access level that a process document gives `entry`, a workflow
  entry, whose process has the access `access`: the lower of the two, `"read"` or
  `"write-no-push"`; nil where neither lowers the harness's level, as `write` does not.
  """
  @spec document_access(map, String.t() | nil) :: String.t() | nil
  def document_access(entry, access),
    do: Enum.find(["read", "write-no-push"], &(&1 in [entry["access"], access]))

  @doc """
  workflows/1 is the workflow names of a stage's sequence, in order, a loop's body
  included, each once.
  """
  @spec workflows(map) :: [String.t()]
  def workflows(%{} = stage) do
    stage
    |> Map.get("sequence", [])
    |> Enum.flat_map(fn
      %{"loop" => %{"body" => body}} -> body
      entry -> [entry]
    end)
    |> Enum.map(& &1["workflow"])
    |> Enum.uniq()
  end

  @doc false
  # kept_workflows/1 is the workflows whose overrides the workspace `workspace` (a
  # workspace or its id) keeps (the moduledoc): those of its current version and its trials,
  # and the workflow of each of its runs that
  # has not ended, as a claim reads a queued run's settings
  # (`Apiary.Dispatches.RunSettings.hold/1`), and reads them again after a lease lapses.
  # The one answer to whether an override is kept; read without a lock.
  @spec kept_workflows(%Workspace{} | Ecto.UUID.t()) :: MapSet.t(String.t())
  def kept_workflows(%Workspace{} = workspace) do
    running =
      Repo.all(
        from r in DispatchRun,
          # Read through the index on the organisation and the workspace.
          where:
            r.organisation_id == ^workspace.organisation_id and
              r.workspace_id == ^workspace.id,
          where: r.state != :ended and not is_nil(r.workflow),
          distinct: true,
          select: r.workflow
      )

    for version <- [current(workspace) | trials(workspace)],
        stage <- stages(version),
        workflow <- workflows(stage),
        is_binary(workflow),
        into: MapSet.new(running),
        do: workflow
  end

  def kept_workflows(id) when is_binary(id), do: kept_workflows(Repo.get!(Workspace, id))

  @doc false
  # delete_leftovers/2 deletes the overrides of `workspace` that are no longer kept
  # (`kept_workflows/1`): its model choices of level 4 and its time limits, each with its
  # audit entry as `scope`. The caller holds the workspace's row `FOR NO KEY UPDATE`, in
  # its transaction. `:ok`, or `{:error, reason}` of a delete. With the feature
  # `workflow_model` off, it deletes nothing (the moduledoc).
  @spec delete_leftovers(Scope.t(), %Workspace{}) :: :ok | {:error, term}
  def delete_leftovers(%Scope{} = scope, %Workspace{} = workspace) do
    if Apiary.Stages.on?() do
      kept = kept_workflows(workspace)

      with :ok <- Apiary.ModelChoices.delete_unkept(scope, workspace, kept),
           do: Apiary.TimeLimits.delete_unkept(scope, workspace, kept)
    else
      :ok
    end
  end

  @doc false
  # delete_leftovers_later/1 enqueues, in the caller's transaction, one
  # `Apiary.Processes.LeftoversJob` for each workspace of `places`, each a pair of an
  # organisation's id and a workspace's id: it runs once the transaction commits. With
  # the feature `workflow_model` off, none.
  @spec delete_leftovers_later([{Ecto.UUID.t(), Ecto.UUID.t()}]) :: :ok
  def delete_leftovers_later(places) when is_list(places) do
    if Apiary.Stages.on?() do
      for {organisation_id, workspace_id} <- Enum.uniq(places) do
        {:ok, _job} =
          Oban.insert(Apiary.Processes.LeftoversJob.for_workspace(organisation_id, workspace_id))
      end
    end

    :ok
  end

  @doc false
  # delete_leftovers_after_runs/1 enqueues, in the caller's transaction, which ended the
  # runs of the queue `dispatch_run_ids`, the deletion of the overrides that only those
  # runs kept (`kept_workflows/1`): one job for each workspace with a run of a workflow
  # that has an override there. Read without a lock.
  @spec delete_leftovers_after_runs([Ecto.UUID.t()]) :: :ok
  def delete_leftovers_after_runs([]), do: :ok

  def delete_leftovers_after_runs(dispatch_run_ids) when is_list(dispatch_run_ids) do
    if Apiary.Stages.on?() do
      choice =
        from c in Apiary.ModelChoices.ModelChoice,
          where:
            c.workspace_id == parent_as(:run).workspace_id and is_nil(c.target_id) and
              c.workflow == parent_as(:run).workflow

      limit =
        from l in Apiary.TimeLimits.TimeLimit,
          where:
            l.workspace_id == parent_as(:run).workspace_id and is_nil(l.target_id) and
              l.workflow == parent_as(:run).workflow

      Repo.all(
        from r in DispatchRun,
          as: :run,
          where: r.id in ^dispatch_run_ids and not is_nil(r.workflow),
          where: exists(choice) or exists(limit),
          distinct: true,
          select: {r.organisation_id, r.workspace_id}
      )
      |> delete_leftovers_later()
    else
      :ok
    end
  end

  @doc false
  # delete_leftovers_now/1 deletes the scope's workspace's overrides that are no longer
  # kept, in a new transaction that takes the rows in the lock order: the organisation's
  # rows, then the workspace's row `FOR NO KEY UPDATE`. `Apiary.Processes.LeftoversJob`
  # runs it after a work item closes or is undone, or a run ends. `:ok`;
  # `{:error, :not_found}` for a workspace gone,
  # or one that is, or whose organisation is, marked for deletion, as `Apiary.Access`
  # answers for those; or a delete's error.
  @spec delete_leftovers_now(Scope.t()) :: :ok | {:error, term}
  def delete_leftovers_now(%Scope{workspace: %Workspace{} = workspace} = scope) do
    Repo.transact(fn ->
      :ok = Access.lock_places(scope)

      held =
        Repo.one(
          from w in Workspace,
            where: w.id == ^workspace.id and w.organisation_id == ^scope.organisation.id,
            lock: "FOR NO KEY UPDATE"
        )

      if is_nil(held) or Apiary.Organisations.marked?(scope.organisation) or
           Apiary.Organisations.marked?(held) do
        {:error, :not_found}
      else
        with :ok <- delete_leftovers(scope, held), do: {:ok, :ok}
      end
    end)
    |> case do
      {:ok, :ok} -> :ok
      error -> error
    end
  end

  ## Reading the versions

  @doc """
  current/1 is the workspace's current version. A workspace with no version yet gets
  version 1 here, a copy of its type's default (`copy_default/1`).
  """
  @spec current(%Workspace{}) :: Version.t()
  def current(%Workspace{} = workspace) do
    case current_row(workspace) do
      %Version{} = version ->
        version

      nil ->
        # Two first reads at once insert one row; the other's insert does nothing.
        {:ok, _inserted_or_none} = copy_default(workspace, on_conflict: :nothing)
        current_row(workspace) || raise(Ecto.NoResultsError, queryable: Version)
    end
  end

  @doc false
  # current_or_nil/1 is the workspace's current version, nil for a workspace with none.
  # Unlike `current/1`, it inserts no version.
  @spec current_or_nil(%Workspace{}) :: Version.t() | nil
  def current_or_nil(%Workspace{} = workspace), do: current_row(workspace)

  defp current_row(%Workspace{id: id}, lock \\ nil) do
    query = from v in Version, where: v.workspace_id == ^id and v.status == :current
    query = if lock == :update, do: lock(query, "FOR UPDATE"), else: query
    Repo.one(query)
  end

  @doc """
  export/1 is the bytes of the workspace's `process.yaml`, from its current version
  (`Apiary.Processes.Export`). It checks no access, as `current/1` checks none.
  """
  @spec export(%Workspace{}) :: binary
  def export(%Workspace{} = workspace), do: Export.file(workspace)

  @doc """
  copy_default/1 inserts the workspace's version 1, a copy of the newest version of its
  type's default process (`Apiary.Processes.TypeTemplates.newest/1`), with no author and
  that version's `{type, number}` as its `template`: called where the workspace is
  created, in that transaction. `{:ok, version}`.
  """
  @spec copy_default(%Workspace{}, keyword) :: {:ok, Version.t()} | {:error, term}
  def copy_default(%Workspace{} = workspace, opts \\ []) do
    key = Domain.definition(Domain.for_workspace(workspace)).key
    newest = TypeTemplates.newest(key)

    insert_first(workspace, newest.document, %{"type" => key, "version" => newest.number}, opts)
  end

  @doc """
  copy_qory_template/2 inserts version 1 of `workspace`, made from the Qory template at
  `commit`, whose files are kept (Apiary.Harnesses.Qory.read/1), with no author: the
  newest version of its type's default process, once a copy of the template at `commit`
  where no instance admin has saved one (Apiary.Processes.TypeTemplates.newest/2), and
  the record of the template (the moduledoc). Called where the workspace is created, in that transaction. `{:ok, version}`, or `{:error, errors}` for a schema of
  type settings in the template that fails a value the workspace's runs can have
  (`check_type_settings/2`).
  """
  @spec copy_qory_template(%Workspace{}, String.t()) :: {:ok, Version.t()} | {:error, term}
  def copy_qory_template(%Workspace{} = workspace, commit) when is_binary(commit) do
    %{key: key, template: module} = Domain.definition(Domain.for_workspace(workspace))
    newest = TypeTemplates.newest(key, commit)
    template = Qory.template(commit, module)

    record =
      %{
        "source" => "qory",
        "git" => Qory.git(),
        "commit" => commit,
        "module" => module,
        "stack" => Workspace.qory_stack(workspace),
        "type" => template.type,
        "version" => newest.number
      }
      |> with_type_entries(template)

    with :ok <- check_type_settings(workspace, template.type_settings) do
      insert_first(workspace, newest.document, record, [])
    end
  end

  @doc false
  # with_type_entries/2 is `record`, the `template` a version keeps, with `artifact_types`:
  # the entries of the template's `artifact_types` that have `deliver` or `audience`, or
  # that define a structured type with a JSON Schema (`schema_entries/1`), as the file has
  # them, where it has any (`Apiary.Processes.Version`). `template` is a template as
  # `Apiary.Harnesses.Reader.template/1` reads it.
  @spec with_type_entries(map, map) :: map
  def with_type_entries(record, %{artifact_types: listed}) when is_list(listed) do
    keep? = &(is_map(&1["deliver"]) or Map.has_key?(&1, "audience") or schema_entry?(&1))

    case Enum.filter(listed, keep?) do
      [] -> record
      kept -> Map.put(record, "artifact_types", kept)
    end
  end

  def with_type_entries(record, _template), do: record

  @doc false
  # with_type_settings/2 is `record`, the `template` a version keeps, with
  # `type_settings_schema`, the JSON Schema of type settings that `template`, a template as
  # `Apiary.Harnesses.Reader.template/1` reads it, registers, where `record` is of a harness
  # repository and `template` registers one: the instance keeps no files of a harness
  # repository (`type_settings_schema/1`).
  @spec with_type_settings(map, map) :: map
  def with_type_settings(%{"source" => "repository"} = record, %{type_settings: %{} = schema}),
    do: Map.put(record, "type_settings_schema", schema)

  def with_type_settings(record, _template), do: record

  @doc false
  # type_settings_schema/1 is the JSON Schema of type settings that the process of
  # `record`, the record of a harness commit (`harness_template/1`), registers: for a Qory
  # harness record, read from the files kept for its commit (`Qory.template/2`); for a
  # harness repository's record, the schema in the record (`with_type_settings/2`).
  # Nil for none, and for no record.
  @spec type_settings_schema(map | nil) :: map | nil
  def type_settings_schema(%{"source" => "qory", "commit" => commit, "module" => module})
      when is_binary(commit) and is_binary(module) do
    case Qory.template(commit, module) do
      %{type_settings: schema} -> schema
      nil -> nil
    end
  end

  def type_settings_schema(%{"source" => "repository"} = record),
    do: record["type_settings_schema"]

  def type_settings_schema(_record), do: nil

  @doc false
  # check_type_settings/2 checks every type settings value a run of a workspace of
  # `domain_of`, a workspace or a domain module, can have (`Domain.type_settings_values/1`)
  # against `schema`, the JSON Schema of type settings that a saved process registers
  # (`CustomSchema.validate/2`): `:ok`, or `{:error, [error]}` for the first value that
  # fails it, with `detail` `{value, words}`, `words` why the schema fails it.
  # shortcut: a process that registers no schema of type settings saves, and its runs get
  # type settings unchecked; replace when the process contract requires the schema.
  @spec check_type_settings(%Workspace{} | module, map | nil) :: :ok | {:error, [error]}
  def check_type_settings(_domain_of, nil), do: :ok

  def check_type_settings(%Workspace{} = workspace, %{} = schema),
    do: check_type_settings(Domain.for_workspace(workspace), schema)

  def check_type_settings(domain, %{} = schema) when is_atom(domain) do
    domain
    |> Domain.type_settings_values()
    |> Enum.find_value(:ok, fn value ->
      case CustomSchema.validate(value, schema) do
        :ok ->
          nil

        {:error, refusal} ->
          {:error,
           [%{path: "#", error: :type_settings_schema, detail: {value, schema_words(refusal)}}]}
      end
    end)
  end

  @doc false
  # schema_words/1 is why `CustomSchema.validate/2` returns `refusal` for a value: the
  # first failing place's message, or the artifact check's words for `:limits`, `:budget`
  # and `:unbuildable` (`Apiary.Artifacts.Format.refused/1`).
  @spec schema_words(CustomSchema.refusal()) :: String.t()
  def schema_words({:schema, %{error: words}}), do: words
  def schema_words(refusal), do: Format.refused(refusal).error

  @doc false
  # delivered_entries/1 is the entries of `artifact_types` in `record` (`with_type_entries/2`)
  # of the types the process delivers: a structured type whose `deliver` has `send`
  # `end_of_run` or `after_gate`. [] for a record with none, and for nil.
  @spec delivered_entries(map | nil) :: [map]
  def delivered_entries(%{"artifact_types" => listed}) when is_list(listed) do
    for %{"name" => name, "base_view" => "structured", "deliver" => %{"send" => send}} = entry
        when is_binary(name) and send in ["end_of_run", "after_gate"] <- listed,
        do: entry
  end

  def delivered_entries(_record), do: []

  @doc false
  # schema_entries/1 is the entries of `artifact_types` in `record` (`with_type_entries/2`)
  # that define a structured type with a JSON Schema: a run's version of a custom type of
  # that name is checked against the entry's `json_schema`, not against the workspace's
  # type (`Apiary.Artifacts`). [] for a record with none, such as one saved before records
  # kept such entries without `deliver`, and for nil.
  @spec schema_entries(map | nil) :: [map]
  def schema_entries(%{"artifact_types" => listed}) when is_list(listed),
    do: Enum.filter(listed, &schema_entry?/1)

  def schema_entries(_record), do: []

  @doc """
  agent_types/1 is the names of the artifact types whose entry in `artifact_types` of
  `record`, the record of a harness commit (`harness_template/1`), has `audience: agents`:
  their versions are written for the agents' work, and the work item page shows them
  apart from the outputs for people. An entry with `audience: people`, or with none, is
  for people. Empty for a record with no such entry, and for nil. It reads no type's name.
  """
  @spec agent_types(map | nil) :: MapSet.t(String.t())
  def agent_types(%{"artifact_types" => listed}) when is_list(listed),
    do: for(%{"name" => name, "audience" => "agents"} <- listed, into: MapSet.new(), do: name)

  def agent_types(_record), do: MapSet.new()

  defp schema_entry?(%{"name" => name, "base_view" => "structured", "json_schema" => %{}})
       when is_binary(name),
       do: true

  defp schema_entry?(_entry), do: false

  @doc """
  copy_template/4 inserts version 1 of `workspace`, made from a template of a harness
  source by the person `author_id`: `document`, the template's process, and `template`, its
  record (Apiary.Stacks.Sources.save_start/3). The author is the scope's person, because
  a version with no author reads as copied from the workspace type on the Workflows page.
  Called where the workspace is created, in that transaction. `{:ok, version}`.
  """
  @spec copy_template(%Workspace{}, document, map, Ecto.UUID.t() | nil) ::
          {:ok, Version.t()} | {:error, term}
  def copy_template(%Workspace{} = workspace, document, %{} = template, author_id) do
    workspace
    |> first_version(document, template)
    |> Map.put(:author_id, author_id)
    |> Repo.insert()
  end

  defp insert_first(%Workspace{} = workspace, document, template, opts),
    do: workspace |> first_version(document, template) |> Repo.insert(opts)

  defp first_version(%Workspace{} = workspace, document, template) do
    %Version{
      organisation_id: workspace.organisation_id,
      workspace_id: workspace.id,
      public_id: Apiary.PublicId.generate("pv"),
      number: 1,
      status: :current,
      document: document,
      template: template
    }
  end

  @doc """
  get_version!/1 is the version with the id `id`, its row id or its public id (`pv_…`).
  Raises `Ecto.NoResultsError` for none.
  """
  @spec get_version!(String.t()) :: Version.t()
  def get_version!("pv_" <> _rest = public_id), do: Repo.get_by!(Version, public_id: public_id)
  def get_version!(id) when is_binary(id), do: Repo.get!(Version, id)

  @doc "list_versions/1 is every version of the workspace, the newest first."
  @spec list_versions(%Workspace{}) :: [Version.t()]
  def list_versions(%Workspace{id: id}) do
    Repo.all(from v in Version, where: v.workspace_id == ^id, order_by: [desc: v.number])
  end

  @doc false
  # by_id/3 is each process and each stage of `version`, the workspace's current one, by its
  # id, with the processes and stages of `ids` that it has no more as the newest version that
  # had them has them: its `process`, its `stage`, nil for a process, the `version` that has
  # it, and `removed`, false for one of the current version and for one that a trial alone
  # has. The other versions are read only where `version` lacks one of `ids`. None for a nil
  # `version`.
  @spec by_id(%Workspace{}, Version.t() | nil, [String.t()]) :: %{
          String.t() => %{
            process: map,
            stage: map | nil,
            version: Version.t(),
            removed: boolean
          }
        }
  def by_id(_workspace, nil, _ids), do: %{}

  def by_id(%Workspace{} = workspace, %Version{} = version, ids) do
    current = parts(version, false)

    if Enum.all?(ids, &is_map_key(current, &1)) do
      current
    else
      for past <- Enum.reverse(list_versions(workspace)), reduce: %{} do
        parts -> Map.merge(parts, parts(past, past.status != :trial))
      end
      |> Map.merge(current)
    end
  end

  defp parts(version, removed) do
    for process <- processes(version),
        stage <- [nil | List.wrap(process["stages"])],
        id = (stage || process)["id"],
        into: %{},
        do: {id, %{process: process, stage: stage, version: version, removed: removed}}
  end

  @doc """
  version_for/1 is the version the work item is in. In a member's act (`in_version/2`) it
  is the act's. Elsewhere it is the trial its newest run of its take in ran under, while
  that is still a trial and no member moved the work item on since, or only it has the
  work item's stage; else its workspace's current version. The work item stores none. A run that is not ended keeps the version it
  was claimed on (`dispatch_runs.process_version_id`).
  """
  @spec version_for(%WorkItem{}) :: Version.t()
  def version_for(%WorkItem{workspace_id: workspace_id} = work_item) do
    act_version(workspace_id) || trial_of(work_item) ||
      current(Repo.get!(Workspace, workspace_id))
  end

  defp trial_of(%WorkItem{take_in: nil}), do: nil

  defp trial_of(%WorkItem{id: id, take_in: take_in, workspace_id: workspace_id} = work_item) do
    newest =
      Repo.one(
        from r in DispatchRun,
          left_join: v in Version,
          on: v.id == r.process_version_id and v.workspace_id == ^workspace_id,
          where: r.work_item_id == ^id and r.take_in == ^take_in,
          order_by: [desc: r.attempt],
          limit: 1,
          select: {v, r.inserted_at}
      )

    with {%Version{status: :trial} = trial, at} <- newest,
         true <- not moved_since?(id, at) or only_in?(trial, work_item) do
      trial
    else
      _none -> nil
    end
  end

  # Whether the work item is in a stage that `trial` has and the current version has not.
  defp only_in?(trial, %WorkItem{stage_id: stage_id, workspace_id: workspace_id}) do
    stage(trial, stage_id) != nil and
      stage(current(Repo.get!(Workspace, workspace_id)), stage_id) == nil
  end

  # Whether a member decided at a gate, moved the work item or resolved an escalation after
  # `at`: an act that started no run, as a run it started is the newest.
  defp moved_since?(work_item_id, at) do
    Repo.exists?(
      from d in GateDecision,
        where: d.work_item_id == ^work_item_id and d.inserted_at > ^at,
        where: not is_nil(d.user_id)
    ) or
      Repo.exists?(
        from e in Escalation,
          where: e.work_item_id == ^work_item_id and e.resolved_at > ^at,
          where: not is_nil(e.resolved_by_id)
      )
  end

  @doc false
  # in_version/2 runs `fun`, a member's act, such as `Apiary.Stages.approve/4` or a take in,
  # or a read of what one starts, such as `Apiary.Stages.starts_in/4`, in `version`: the
  # trial the member picked (`Apiary.Stages.pick/2`), or `:current`.
  @spec in_version(Version.t() | :current, (-> result)) :: result when result: term
  def in_version(version, fun) do
    before = Process.put(@act_version, version)

    try do
      fun.()
    after
      if before, do: Process.put(@act_version, before), else: Process.delete(@act_version)
    end
  end

  @doc false
  # in_act?/0 is whether a member's act runs now (`in_version/2`).
  @spec in_act?() :: boolean
  def in_act?, do: Process.get(@act_version) != nil

  @doc false
  # act_version/1 is the version of the member's act that runs now (`in_version/2`), in the
  # workspace `workspace_id`; nil outside one.
  @spec act_version(Ecto.UUID.t()) :: Version.t() | nil
  def act_version(workspace_id) do
    case Process.get(@act_version) do
      nil -> nil
      %Version{workspace_id: ^workspace_id} = version -> version
      _current -> current(Repo.get!(Workspace, workspace_id))
    end
  end

  @doc "trials/1 is the workspace's trial versions, the newest first."
  @spec trials(%Workspace{}) :: [Version.t()]
  def trials(%Workspace{} = workspace),
    do: workspace |> list_versions() |> Enum.filter(&(&1.status == :trial))

  ## Changing the versions

  @doc """
  save/4 saves `document` as a new version of the workspace, the scope's, under
  `process.edit`. The new version is current, and the version that was current is past;
  with `trial: true` it is a trial, and the current version stays. `based_on:`, a
  version of the workspace, is the version the save starts from, the current one by
  default. A stage with no `id` is given a new one (`new_stage_id/0`). The order of a v2
  document's processes is their rank, so one save keeps every process, its starts and the
  rank.

  `{:ok, version}`; `{:error, errors}` (`t:error/0`) for a document `validate/1` refuses,
  for a schema of type settings, of the harness commit the version the save starts from
  was made from (`type_settings_schema/1`), that fails a value the workspace's runs can
  have (`check_type_settings/2`), or for a document that is the document of the version
  the save starts from; or a reason of
  `Apiary.Access`. A machine type key the instance has no type for is kept: its runs
  start on the workspace's default type (`Apiary.MachineTypes`).
  """
  @spec save(Scope.t(), %Workspace{}, term, keyword) ::
          {:ok, Version.t()} | {:error, [error] | Access.reason()}
  def save(%Scope{} = scope, %Workspace{} = workspace, document, opts \\ []) do
    trial? = Keyword.get(opts, :trial, false)
    document = with_stage_ids(document)

    Repo.transact(fn ->
      with {:ok, scope, workspace} <- hold(scope, workspace),
           :ok <- Access.check(scope, :"process.edit", workspace),
           :ok <-
             validate(
               document,
               declared_access(workspace),
               workspace_models(workspace, document)
             ),
           {:ok, base} <- base(workspace, Keyword.get(opts, :based_on)),
           :ok <- changed(base, document),
           :ok <- check_type_settings(workspace, type_settings_schema(harness_template(base))),
           :ok <- Apiary.MachineTypes.hold(),
           {:ok, version} <- insert_version(scope, workspace, base, document, trial?, nil),
           :ok <- if(trial?, do: :ok, else: put_keep_latest(workspace, false)),
           :ok <- if(trial?, do: :ok, else: Apiary.Stages.renew_items(workspace.id)),
           {:ok, _entry} <-
             record(scope, workspace, version, if(trial?, do: "save_trial", else: "save"), %{
               based_on: base.number
             }),
           :ok <- delete_leftovers(scope, workspace) do
        {:ok, version}
      end
    end)
  end

  # The switch that keeps the process at the latest commit of its harness
  # (`Apiary.Processes.HarnessUpdate`): a person's save of edits turns it off, and a
  # trial changes it only when it becomes current (`make_current/2`).
  defp put_keep_latest(%Workspace{id: id}, on?) do
    {1, _rows} =
      Repo.update_all(from(w in Workspace, where: w.id == ^id), set: [keep_process_latest: on?])

    :ok
  end

  @doc """
  save_harness/5 saves `document`, the process of the workspace's harness at a commit, as
  a version of the workspace, with `template` as its `template`: the record of that
  commit (`harness_template/1`). `Apiary.Processes.HarnessUpdate` calls it, in its
  transaction. It saves as `save/4` saves, under `process.edit`, a trial with
  `trial: true`, and with these differences:

    * `based_on:`, a version of the workspace, is required, and must be the current
      version still, else `{:error, :stale}`: the version the difference was read
      against;
    * the document may be the document of that version, since the commit changes; only
      the same document at the same commit is `:unchanged`;
    * the switch that keeps the process at the latest is not changed here;
    * `levels:`, the access level each workflow of the harness declares, by name, checks
      the stages with `shared_run: true` as `save/4` does (`validate/3`); none by default;
    * `models:`, the workspace's model choices (`workspace_models/2`), checks those
      stages' model providers as `save/4` does; none by default;
    * the schema of type settings is the one `template` has (`type_settings_schema/1`),
      checked as `save/4` checks it;
    * for the instance's scope (`Apiary.Accounts.Scope.for_instance/2`), with no person,
      it checks no access: the switch's update, which no person starts. Its version has
      no author.

  The audit entry is `save` or `save_trial`, with the commit as `harness_commit`.
  `{:ok, version}`, or `save/4`'s errors.
  """
  @spec save_harness(Scope.t(), %Workspace{}, document, map, keyword) ::
          {:ok, Version.t()} | {:error, [error] | :stale | Access.reason()}
  def save_harness(%Scope{} = scope, %Workspace{} = workspace, document, template, opts)
      when is_map(template) do
    trial? = Keyword.get(opts, :trial, false)
    document = with_stage_ids(document)

    Repo.transact(fn ->
      with {:ok, scope, workspace} <- hold(scope, workspace),
           :ok <- harness_access(scope, workspace),
           :ok <-
             validate(
               document,
               Keyword.get(opts, :levels, %{}),
               Keyword.get(opts, :models)
             ),
           :ok <- check_type_settings(workspace, type_settings_schema(template)),
           :ok <- Apiary.MachineTypes.hold(),
           {:ok, base} <- base(workspace, Keyword.fetch!(opts, :based_on)),
           :ok <- still_current(workspace, base),
           :ok <- changed_at(base, document, template),
           {:ok, version} <- insert_version(scope, workspace, base, document, trial?, template),
           :ok <- if(trial?, do: :ok, else: Apiary.Stages.renew_items(workspace.id)),
           {:ok, _entry} <-
             record(scope, workspace, version, if(trial?, do: "save_trial", else: "save"), %{
               based_on: base.number,
               harness_commit: template["commit"]
             }),
           :ok <- delete_leftovers(scope, workspace) do
        {:ok, version}
      end
    end)
  end

  defp harness_access(%Scope{instance: true, user: nil}, _workspace), do: :ok
  defp harness_access(scope, workspace), do: Access.check(scope, :"process.edit", workspace)

  defp still_current(workspace, %Version{id: id}) do
    case current_row(workspace, :update) do
      %Version{id: ^id} -> :ok
      _other -> {:error, :stale}
    end
  end

  defp changed_at(%Version{document: document} = base, document, template) do
    if harness_template(base)["commit"] == template["commit"],
      do: {:error, [%{path: "#", error: :unchanged, detail: nil}]},
      else: :ok
  end

  defp changed_at(_base, _document, _template), do: :ok

  @doc """
  harness_template/1 is the record of the harness commit that `version` (a version or its
  row id) was made from: its `template` where that has a `commit`, else the `template` of
  the nearest version it was based on (`based_on_id`, then that version's, and so on)
  that has one. Nil for none, as for a workspace made with no template. A run composes the
  newest commit of the branch its harness follows, which can be another one
  (`run_record/1`). A record found on a version it was based on
  leaves out `submit`, so that only the version saved with the submit step has it
  (`Apiary.Processes.Version`).
  """
  @spec harness_template(Version.t() | Ecto.UUID.t() | nil) :: map | nil
  def harness_template(nil), do: nil

  def harness_template(%Version{template: %{"commit" => commit} = template})
      when is_binary(commit),
      do: template

  def harness_template(%Version{id: id}), do: harness_template(id)

  def harness_template(id) when is_binary(id) do
    case origin(id) do
      {template, _document, 0} -> template
      {template, _document, _depth} -> Map.delete(template, "submit")
      nil -> nil
    end
  end

  @doc """
  run_record/1 is the record of the harness commit that the run of the queue `run`
  composes: the one kept at its claim, else the one of its process version
  (`harness_template/1`). Nil for none.
  """
  @spec run_record(%DispatchRun{}) :: map | nil
  def run_record(%DispatchRun{harness_record: %{} = record}), do: record
  def run_record(%DispatchRun{process_version_id: id}), do: harness_template(id)

  @doc """
  run_number/1 is the number of the version that the run of the queue with the id `id` ran
  under, or waits to; nil for a run with none, and with the workflow model off.
  """
  @spec run_number(Ecto.UUID.t() | nil) :: pos_integer | nil
  def run_number(nil), do: nil

  def run_number(id) do
    if Apiary.Features.on?(:workflow_model) do
      Repo.one(
        from r in DispatchRun,
          join: v in Version,
          on: v.id == r.process_version_id,
          where: r.id == ^id,
          select: v.number
      )
    end
  end

  @doc """
  harness_origin/1 is the version whose `template` `harness_template/1` returns for
  `version`, `version` itself or a version it was based on: that `template` and that
  version's `document`. Nil for none. The document shows whether the harness file at the
  commit has what a later version has, or whether a person's edit added it after.
  """
  @spec harness_origin(Version.t() | Ecto.UUID.t()) :: %{template: map, document: map} | nil
  def harness_origin(%Version{template: %{"commit" => commit} = template} = version)
      when is_binary(commit),
      do: %{template: template, document: version.document}

  def harness_origin(%Version{id: id}), do: harness_origin(id)

  def harness_origin(id) when is_binary(id) do
    case origin(id) do
      {template, document, _depth} -> %{template: template, document: document}
      nil -> nil
    end
  end

  # The `template` and `document` of the version `harness_origin/1` finds for the version
  # `id`, and how many `based_on_id` steps lie between them; nil for none.
  defp origin(id) do
    {:ok, id} = Ecto.UUID.dump(id)

    %{rows: rows} =
      Repo.query!(
        """
        WITH RECURSIVE chain(id, based_on_id, template, depth) AS (
          SELECT id, based_on_id, template, 0 FROM process_versions WHERE id = $1
          UNION ALL
          SELECT v.id, v.based_on_id, v.template, chain.depth + 1
          FROM process_versions v JOIN chain ON v.id = chain.based_on_id
          WHERE chain.template->>'commit' IS NULL AND chain.depth < 10000
        )
        SELECT c.template, v.document, c.depth FROM chain c
        JOIN process_versions v ON v.id = c.id
        WHERE c.template->>'commit' IS NOT NULL
        ORDER BY c.depth LIMIT 1
        """,
        [id]
      )

    case rows do
      [[template, document, depth]] -> {template, document, depth}
      [] -> nil
    end
  end

  @doc false
  # The document with a new id (`new_stage_id/0`) on each stage that has none, in each
  # process of a v2 document.
  def with_stage_ids(%{"processes" => processes} = document) when is_list(processes),
    do: %{document | "processes" => Enum.map(processes, &with_stage_ids/1)}

  def with_stage_ids(%{"stages" => stages} = document) when is_list(stages) do
    stages =
      Enum.map(stages, fn
        %{} = stage when not is_map_key(stage, "id") -> Map.put(stage, "id", new_stage_id())
        stage -> stage
      end)

    %{document | "stages" => stages}
  end

  def with_stage_ids(document), do: document

  defp base(workspace, nil), do: {:ok, current(workspace)}

  defp base(workspace, %Version{id: id}), do: base(workspace, id)

  defp base(%Workspace{id: workspace_id}, id) when is_binary(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Version{} = version <-
           Repo.one(from v in Version, where: v.id == ^id and v.workspace_id == ^workspace_id) do
      {:ok, version}
    else
      _none -> {:error, :not_found}
    end
  end

  defp changed(%Version{document: document}, document),
    do: {:error, [%{path: "#", error: :unchanged, detail: nil}]}

  defp changed(_base, _document), do: :ok

  defp insert_version(scope, workspace, base, document, trial?, template) do
    number =
      Repo.one(from v in Version, where: v.workspace_id == ^workspace.id, select: max(v.number))

    status =
      if trial? do
        :trial
      else
        retire_current(workspace)
        :current
      end

    Repo.insert(%Version{
      organisation_id: workspace.organisation_id,
      workspace_id: workspace.id,
      public_id: Apiary.PublicId.generate("pv"),
      number: (number || 0) + 1,
      status: status,
      document: document,
      template: template,
      author_id: scope.user && scope.user.id,
      based_on_id: base.id
    })
  end

  defp retire_current(%Workspace{id: id}) do
    Repo.update_all(
      from(v in Version, where: v.workspace_id == ^id and v.status == :current),
      set: [status: :past, updated_at: DateTime.utc_now()]
    )
  end

  @doc """
  make_current/2 makes the trial `trial` the workspace's current version, under
  `process.edit`; the version that was current is past. It counts as a person's save: it turns the
  switch Keep the process at the latest off (`Apiary.Processes.HarnessUpdate`); for a
  trial saved from the harness, which has the harness commit as its `template`, it
  copies the template's stack, as a Save under Update from harness does, under
  `harness.save` too, and turns the switch on. `{:ok, version}`; `{:error, :not_trial}`
  for a version that is not a trial, made current or dropped since it was read;
  `{:error, :choice_changed}` for a trial saved from a harness choice that is no longer
  the workspace's; `{:error, :shared}` for a stack to copy into the harness the
  organisation shares; or a reason of `Apiary.Access`.
  """
  @spec make_current(Scope.t(), Version.t()) ::
          {:ok, Version.t()}
          | {:error, :not_trial | :choice_changed | :shared | :invalid | Access.reason()}
  def make_current(%Scope{} = scope, %Version{} = trial) do
    Repo.transact(fn ->
      with {:ok, scope, workspace} <- hold(scope, trial),
           :ok <- Access.check(scope, :"process.edit", trial),
           :ok <- Apiary.MachineTypes.hold(),
           {:ok, trial} <- held_trial(trial),
           replaced = current_row(workspace, :update),
           _retired = retire_current(workspace),
           {:ok, version} <- trial |> Ecto.Changeset.change(status: :current) |> Repo.update(),
           :ok <- made_current(scope, workspace, version),
           :ok <- Apiary.Stages.renew_items(workspace.id),
           {:ok, _entry} <-
             record(scope, workspace, version, "make_current", %{
               replaced: replaced && replaced.number
             }),
           :ok <- delete_leftovers(scope, workspace) do
        {:ok, version}
      end
    end)
  end

  # A trial made current counts as a person's save: a trial of edits turns the switch
  # Keep the process at the latest off; a trial saved from the harness, whose `template`
  # has its commit, copies the template's stack as Save under Update from harness does,
  # under `harness.save`, where the workspace's harness choice is still the one of the
  # template (Apiary.Processes.HarnessUpdate.copy_template_stack/3), and turns the switch
  # on.
  defp made_current(scope, workspace, %Version{template: %{"commit" => commit} = template})
       when is_binary(commit) do
    with :ok <- HarnessUpdate.copy_template_stack(scope, workspace, template),
         do: put_keep_latest(workspace, true)
  end

  defp made_current(_scope, workspace, _version), do: put_keep_latest(workspace, false)

  @doc """
  drop_trial/2 drops the trial `trial`, under `process.edit`. `{:ok, version}`, the
  dropped version; `{:error, :not_trial}` for a version that is not a trial; or a reason
  of `Apiary.Access`.
  """
  @spec drop_trial(Scope.t(), Version.t()) ::
          {:ok, Version.t()}
          | {:error, :not_trial | Access.reason()}
  def drop_trial(%Scope{} = scope, %Version{} = trial) do
    Repo.transact(fn ->
      with {:ok, scope, workspace} <- hold(scope, trial),
           :ok <- Access.check(scope, :"process.edit", trial),
           :ok <- Apiary.MachineTypes.hold(),
           {:ok, trial} <- held_trial(trial),
           {:ok, version} <- trial |> Ecto.Changeset.change(status: :dropped) |> Repo.update(),
           {:ok, _entry} <- record(scope, workspace, version, "drop_trial", %{}),
           :ok <- Apiary.Stages.renew_items(workspace.id),
           # The waiting runs of the trial are on the current version now, and keep none of
           # its overrides.
           :ok <- delete_leftovers(scope, workspace) do
        {:ok, version}
      end
    end)
  end

  defp held_trial(%Version{id: id}) do
    case Repo.one(from v in Version, where: v.id == ^id, lock: "FOR UPDATE") do
      %Version{status: :trial} = trial -> {:ok, trial}
      _other -> {:error, :not_trial}
    end
  end

  # hold/2 holds the scope's places and the workspace of `subject`, the workspace `FOR NO
  # KEY UPDATE`, so the changes of one workspace's process take turns, and reads the scope
  # again:
  # `{:ok, scope, workspace}`, or `{:error, :not_found}` for a subject of another
  # workspace than the scope's.
  @spec hold(Scope.t(), %Workspace{} | %{workspace_id: Ecto.UUID.t()}) ::
          {:ok, Scope.t(), %Workspace{}} | {:error, :not_found}
  defp hold(%Scope{} = scope, subject) do
    :ok = Access.lock_places(scope)
    workspace_id = workspace_id(subject)

    with %Workspace{id: ^workspace_id} <- scope.workspace,
         %Workspace{} = workspace <-
           Repo.one(
             from w in Workspace,
               where: w.id == ^workspace_id and w.organisation_id == ^scope.organisation.id,
               lock: "FOR NO KEY UPDATE"
           ) do
      {:ok, Access.reload(scope, lock: :share), workspace}
    else
      _other -> {:error, :not_found}
    end
  end

  defp workspace_id(%Workspace{id: id}), do: id
  defp workspace_id(%{workspace_id: id}), do: id

  defp record(scope, workspace, version, change, details) do
    Audit.record(Repo, scope, :"process.edit", workspace, %{
      after: %{process_version: version.number, status: Atom.to_string(version.status)},
      details:
        Map.merge(
          %{change: change, version_id: version.public_id, number: version.number},
          details
        )
    })
  end

  ## A machine type's key changed

  @doc """
  machine_type_versions/1 is each workspace's current and trial version whose document
  uses the machine type key `key`, in its `machine` or in a workflow entry's
  (`Apiary.MachineTypes.uses_key?/2`), in a workspace not marked for deletion, by
  workspace name and number.
  """
  @spec machine_type_versions(String.t()) :: [Version.t()]
  def machine_type_versions(key) when is_binary(key) do
    Repo.all(
      from v in Version,
        join: w in Workspace,
        on: w.id == v.workspace_id,
        where: v.status in [:current, :trial] and is_nil(w.deletion_marked_at),
        order_by: [asc: w.name, asc: v.number],
        preload: [workspace: w]
    )
    |> Enum.filter(&Apiary.MachineTypes.uses_key?(&1.document, key))
  end

  @doc """
  rekey_machine/3 saves, for each version of `machine_type_versions/1` for `from`, a new
  version whose document has the key `to` in each place that had `from`, authored by the
  scope's person, the instance admin who changed the key: current where the version was
  current, which becomes past, and a trial where it was a trial, which is dropped. Every
  run of the queue on the version that waits moves to its new version, which has the same
  stages; `Apiary.MachineTypes.update/3` then changes the key of those on the type
  of key `from`. Past versions keep their
  documents. A new version keeps
  the `template` of a version
  saved from the harness at a commit (`save_harness/5`), so its trial made current
  copies the template's stack and turns Keep the process at the latest on, as the trial
  before it would have. Each new version has an entry `save` or `save_trial` in its
  workspace's trail, with `machine_type`, the key before and after.
  Called by `Apiary.MachineTypes.update/3`, in its transaction, which checks
  `machine_type.rekey`. `{:ok, count}`, the number of versions saved.
  """
  @spec rekey_machine(Scope.t(), String.t(), String.t()) :: {:ok, non_neg_integer}
  def rekey_machine(%Scope{} = scope, from, to) when is_binary(from) and is_binary(to) do
    saved =
      for %Version{} = old <- machine_type_versions(from) do
        workspace = old.workspace
        trial? = old.status == :trial

        {1, _rows} =
          Repo.update_all(from(v in Version, where: v.id == ^old.id),
            set: [status: if(trial?, do: :dropped, else: :past), updated_at: DateTime.utc_now()]
          )

        number =
          Repo.one(
            from v in Version, where: v.workspace_id == ^workspace.id, select: max(v.number)
          )

        version =
          Repo.insert!(%Version{
            organisation_id: workspace.organisation_id,
            workspace_id: workspace.id,
            public_id: Apiary.PublicId.generate("pv"),
            number: number + 1,
            status: old.status,
            document: Apiary.MachineTypes.rekey(old.document, from, to),
            author_id: scope.user && scope.user.id,
            based_on_id: old.id,
            template: harness_commit_template(old)
          })

        Repo.update_all(
          from(r in DispatchRun,
            where: r.process_version_id == ^old.id and r.state == :waiting
          ),
          set: [process_version_id: version.id, updated_at: DateTime.utc_now()]
        )

        organisation = Repo.get!(Apiary.Organisations.Organisation, workspace.organisation_id)
        in_workspace = %{Scope.in_organisation(scope, organisation) | workspace: workspace}

        {:ok, _entry} =
          record(in_workspace, workspace, version, if(trial?, do: "save_trial", else: "save"), %{
            based_on: old.number,
            machine_type: %{from: from, to: to}
          })
      end

    {:ok, length(saved)}
  end

  # The `template` of a version saved from the harness at a commit, which a rekeyed
  # version keeps so that Make current of its trial still copies the template's stack and
  # turns the switch on (`made_current/3`), without `submit` (`Version`); nil for any other
  # version.
  defp harness_commit_template(%Version{template: %{"commit" => commit} = template})
       when is_binary(commit),
       do: Map.delete(template, "submit")

  defp harness_commit_template(%Version{}), do: nil

  ## The differences

  @doc """
  diff/2 is what changed from `older` to `newer`, two versions or documents; `older` nil
  for none, as before version 1. First a change of the document's `machine`, then of its
  `tracks`, then the processes (`processes/1`), matched by `id`: each process `newer` adds
  (`:process_added`) and removes (`:process_removed`), with `%{id, name}`, a change of the
  order of those both have (`:process_order_changed`, `%{}`), and each of those whose
  `start`, `round_limit` or `access` changed (`:process_start_changed`, `%{id, name}`); a
  process with no id, as of a v1 document, is none of these. Then, for each stage of
  `newer` in its order, whether it was added, or renamed, moved, or had its description,
  sequence, inputs, outputs, gate or condition changed, then each stage `older` had and
  `newer` does not, in `older`'s order. A stage is moved when its place among the stages
  both have changed, beyond what another stage's move explains, with `older`'s processes
  in `newer`'s order: a change of the rank alone moves no stage.

  Each change is `{kind, stage_id, detail}`: `%{name, position}` for an added stage
  (position from 0), `%{name}` for a removed one, `%{from, to}` for the rest, the value
  before and after (a position for a move, the document's machine for
  `:machine_changed`, whose stage id is nil, and nil for a stage with no description). A
  document with no `machine` and one with `default` run on the same type: between them
  there is no `:machine_changed`. `:tracks_changed` (stage id nil) is a difference in the
  document's `tracks`, none being the same as an empty list, and `:condition_changed` a
  difference in the stage's own `when` and `unless` (a condition on an input, a loop or an
  entry changes `:inputs_changed` or `:sequence_changed`).
  """
  @spec diff(Version.t() | document | nil, Version.t() | document) :: [change]
  def diff(%Version{document: older}, newer), do: diff(older, newer)
  def diff(older, %Version{document: newer}), do: diff(older, newer)
  def diff(nil, newer), do: diff(%{"stages" => []}, newer)

  def diff(%{} = older, %{} = newer) do
    old_stages = stages(older)
    new_stages = stages(newer)
    old_by_id = Map.new(old_stages, &{&1["id"], &1})
    new_ids = MapSet.new(new_stages, & &1["id"])
    # The older stages in the newer rank of their processes, so that a change of the rank
    # moves no stage.
    in_rank = stages(%{"processes" => in_rank(processes(older), processes(newer))})
    moved = moved(Enum.map(in_rank, & &1["id"]), Enum.map(new_stages, & &1["id"]))

    machine =
      if older != %{"stages" => []} and
           (older["machine"] || "default") != (newer["machine"] || "default"),
         do: [{:machine_changed, nil, %{from: older["machine"], to: newer["machine"]}}],
         else: []

    changed =
      new_stages
      |> Enum.with_index()
      |> Enum.flat_map(fn {stage, position} ->
        id = stage["id"]

        case old_by_id do
          %{^id => old} -> stage_changes(old, stage, Map.get(moved, id))
          _ -> [{:stage_added, id, %{name: stage["name"], position: position}}]
        end
      end)

    removed =
      for stage <- old_stages,
          stage["id"] not in new_ids,
          do: {:stage_removed, stage["id"], %{name: stage["name"]}}

    tracks =
      if older != %{"stages" => []} and (older["tracks"] || []) != (newer["tracks"] || []),
        do: [{:tracks_changed, nil, %{from: older["tracks"], to: newer["tracks"]}}],
        else: []

    machine ++ tracks ++ process_changes(older, newer) ++ changed ++ removed
  end

  # `older` processes in the order of the same processes (by `id`) in `newer`, then those
  # `newer` does not have, in their order.
  defp in_rank(older, newer) do
    rank = newer |> Enum.map(& &1["id"]) |> Enum.with_index() |> Map.new()
    {kept, gone} = Enum.split_with(older, &Map.has_key?(rank, &1["id"]))
    Enum.sort_by(kept, &rank[&1["id"]]) ++ gone
  end

  # The changes of the processes, matched by `id`: each process `newer` adds, each process
  # it removes, a change of the order of those both have, and each of those whose start,
  # round limit or access changed. A process with no id, as of a v1 document, is none of these.
  defp process_changes(older, newer) do
    old = for %{"id" => id} = process <- processes(older), into: %{}, do: {id, process}
    new = for %{"id" => _id} = process <- processes(newer), do: process
    new_ids = MapSet.new(new, & &1["id"])
    both = for %{"id" => id} <- new, Map.has_key?(old, id), do: id

    old_order =
      for %{"id" => id} <- processes(older), MapSet.member?(new_ids, id), do: id

    added =
      for process <- new,
          not Map.has_key?(old, process["id"]),
          do: {:process_added, nil, %{id: process["id"], name: process["name"]}}

    removed =
      for %{"id" => id} = process <- processes(older),
          not MapSet.member?(new_ids, id),
          do: {:process_removed, nil, %{id: id, name: process["name"]}}

    order = if old_order != both, do: [{:process_order_changed, nil, %{}}], else: []

    starts =
      for process <- new,
          old_process = old[process["id"]],
          old_process != nil,
          start_or_limits(old_process) != start_or_limits(process),
          do: {:process_start_changed, nil, %{id: process["id"], name: process["name"]}}

    added ++ removed ++ order ++ starts
  end

  defp start_or_limits(process),
    do: {process["start"] || %{}, process["round_limit"] || 2, process["access"]}

  defp stage_changes(old, new, move) do
    id = new["id"]

    [
      old["name"] != new["name"] && {:stage_renamed, id, %{from: old["name"], to: new["name"]}},
      move && {:stage_moved, id, move},
      old["description"] != new["description"] &&
        {:description_changed, id, %{from: old["description"], to: new["description"]}},
      field_change(:sequence_changed, id, old, new, "sequence"),
      field_change(:inputs_changed, id, old, new, "inputs"),
      field_change(:outputs_changed, id, old, new, "outputs"),
      field_change(:gate_changed, id, old, new, "gate"),
      condition_change(id, old, new)
    ]
    |> Enum.filter(& &1)
  end

  # `:condition_changed` when the stage's own `when` or `unless` differs. A change of the
  # condition of an input, a loop or an entry is part of `:inputs_changed` or
  # `:sequence_changed`.
  defp condition_change(id, old, new) do
    {from, to} = {own_condition(old), own_condition(new)}
    if from != to, do: {:condition_changed, id, %{from: from, to: to}}
  end

  defp own_condition(stage), do: Map.take(stage, ["when", "unless"])

  defp field_change(kind, id, old, new, field) do
    if Map.get(old, field, []) != Map.get(new, field, []),
      do: {kind, id, %{from: Map.get(old, field), to: Map.get(new, field)}}
  end

  # The stages both orders have, outside their longest common subsequence: the fewest
  # moves that turn the older order into the newer. Each with its position before and
  # after, among all the stages of each document.
  defp moved(old_ids, new_ids) do
    common = MapSet.intersection(MapSet.new(old_ids), MapSet.new(new_ids))
    old_common = Enum.filter(old_ids, &(&1 in common))
    new_common = Enum.filter(new_ids, &(&1 in common))
    kept = MapSet.new(lcs(old_common, new_common))
    old_at = old_ids |> Enum.with_index() |> Map.new()
    new_at = new_ids |> Enum.with_index() |> Map.new()

    for id <- new_common, id not in kept, into: %{} do
      {id, %{from: old_at[id], to: new_at[id]}}
    end
  end

  # The longest common subsequence of two lists of distinct ids, at most 50 each.
  defp lcs(a, b) do
    a = List.to_tuple(a)
    b = List.to_tuple(b)
    n = tuple_size(a)
    m = tuple_size(b)

    table =
      for i <- (n - 1)..0//-1, j <- (m - 1)..0//-1, reduce: %{} do
        table ->
          value =
            if elem(a, i) == elem(b, j),
              do: 1 + Map.get(table, {i + 1, j + 1}, 0),
              else: max(Map.get(table, {i + 1, j}, 0), Map.get(table, {i, j + 1}, 0))

          Map.put(table, {i, j}, value)
      end

    walk(a, b, 0, 0, table, [])
  end

  defp walk(a, b, i, j, _table, acc) when i >= tuple_size(a) or j >= tuple_size(b),
    do: Enum.reverse(acc)

  defp walk(a, b, i, j, table, acc) do
    cond do
      elem(a, i) == elem(b, j) ->
        walk(a, b, i + 1, j + 1, table, [elem(a, i) | acc])

      Map.get(table, {i + 1, j}, 0) >= Map.get(table, {i, j + 1}, 0) ->
        walk(a, b, i + 1, j, table, acc)

      true ->
        walk(a, b, i, j + 1, table, acc)
    end
  end

  ## Workflows and types

  @doc """
  record_declared/2 keeps `declared` as the workflows the workspace's harness lists now:
  it replaces the workflows the workspace kept, with the time of this call
  (`declared_snapshot/1`). `declared` is the ids, a map of each id to the access level it
  declares, or a map of each id to `%{access: level, name: name}`, as
  Apiary.Stacks.Sources.chosen_declared/2 returns it for the workspace's harness: its
  choice, else the harness the organisation shares, else the Qory harness, whose
  workflows are `qory_workflows/1`, with no read. An id given with no level declares
  `:read`; one given with no name keeps none. The Workflows page calls it on open, Workspace settings ›
  Harness on open and after a harness choice is saved, and Check again on a work item; a
  saved workflow does not change it. Each name is kept once, sorted, at most 1,000. `:ok`.
  """
  @spec record_declared(%Workspace{}, [String.t()] | %{String.t() => atom | map}) :: :ok
  def record_declared(%Workspace{id: id, organisation_id: organisation_id}, declared)
      when is_list(declared) or is_map(declared) do
    entries =
      declared
      |> declared_entries()
      |> Enum.filter(fn {name, _level, _title} -> is_binary(name) end)
      |> Enum.sort()
      |> Enum.take(@max_declared)

    {_one_or_none, _} =
      Repo.update_all(
        from(w in "workspaces",
          where: w.id == type(^id, :binary_id),
          where: w.organisation_id == type(^organisation_id, :binary_id)
        ),
        set: [
          declared_workflows: Enum.uniq(Enum.map(entries, &elem(&1, 0))),
          declared_access:
            Map.new(entries, fn {name, level, _title} -> {name, level_text(level)} end),
          declared_names:
            for({name, _level, title} <- entries, is_binary(title), into: %{}, do: {name, title}),
          declared_workflows_read_at: DateTime.utc_now()
        ]
      )

    :ok
  end

  defp declared_entries(names) when is_list(names), do: Enum.map(names, &{&1, :read, nil})

  defp declared_entries(declared) when is_map(declared) do
    for {name, value} <- declared do
      case value do
        %{access: level} = entry -> {name, level, Map.get(entry, :name)}
        level -> {name, level, nil}
      end
    end
  end

  defp level_text(:write), do: "write"
  defp level_text(:write_no_push), do: "write-no-push"
  defp level_text(_read), do: "read"

  defp level_atom("write"), do: :write
  defp level_atom("write-no-push"), do: :write_no_push
  defp level_atom(_read), do: :read

  @doc """
  declared_snapshot/1 is the workflows the workspace kept at the last `record_declared/2`:
  `%{names: ids, access: levels, workflow_names: names, read_at: time}`, `levels` the
  access level and `names` the name each id declares, or nil before the first. It covers only the workspace's harness as
  Apiary.Stacks.Sources.chosen_declared/2 finds it (the choice, else the harness the
  organisation shares, else the Qory harness): not a harness file of a repository, and not
  the stack chosen for a target. A snapshot kept before the levels were kept has no level
  for its names, and `access` is empty.
  """
  @spec declared_snapshot(%Workspace{}) ::
          %{
            names: [String.t()],
            access: %{String.t() => atom},
            workflow_names: %{String.t() => String.t()},
            read_at: DateTime.t()
          }
          | nil
  def declared_snapshot(%Workspace{id: id}) do
    Repo.one(
      from w in "workspaces",
        where: w.id == type(^id, :binary_id) and not is_nil(w.declared_workflows_read_at),
        select: %{
          names: w.declared_workflows,
          access: w.declared_access,
          workflow_names: w.declared_names,
          read_at: type(w.declared_workflows_read_at, :utc_datetime_usec)
        }
    )
    |> case do
      nil ->
        nil

      %{names: names, access: access, workflow_names: titles} = snapshot ->
        access = access || %{}
        titles = titles || %{}

        %{
          snapshot
          | access:
              for name <- names, Map.has_key?(access, name), into: %{} do
                {name, level_atom(access[name])}
              end,
            workflow_names: Map.take(titles, names)
        }
    end
  end

  @doc """
  saved_workflow_names/1 is the name kept with each workflow saved on the workspace's
  Harness page, at the workspace or a target of it, by id.
  """
  @spec saved_workflow_names(%Workspace{}) :: %{String.t() => String.t()}
  def saved_workflow_names(%Workspace{id: id, organisation_id: organisation_id}) do
    Map.new(
      Repo.all(
        from s in Stack,
          where: s.organisation_id == ^organisation_id and s.workspace_id == ^id,
          where: not is_nil(s.workflow) and not is_nil(s.workflow_name),
          select: {s.workflow, s.workflow_name}
      )
    )
  end

  @doc """
  declared_workflows/1 is the names of the workflows the workspace may place in a stage,
  sorted: for a workspace on the Qory harness, `qory_workflows/1`; the names of the
  workspace's snapshot (`declared_snapshot/1`), which covers only the workspace's harness,
  as Apiary.Stacks.Sources.chosen_workflows/2 finds it; and the workflow saved on the
  workspace's Harness page, at the workspace or a target of it. Before the first
  snapshot, a workspace on another harness has only the saved workflow.
  """
  @spec declared_workflows(%Workspace{}) :: [String.t()]
  def declared_workflows(%Workspace{} = workspace) do
    workspace
    |> declared_names(saved_workflows(workspace))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  declared_access/1 is the access level each workflow of `declared_workflows/1` declares in
  the workspace's harness, by name: for a workspace on the Qory harness, the levels of
  `qory_workflow_levels/1`; for another harness, the levels of the workspace's snapshot
  (`declared_snapshot/1`). A workflow with no level known, such as the workflow saved on
  the Harness page, or a name of a snapshot kept before the levels were, has no key.
  """
  @spec declared_access(%Workspace{}) :: %{String.t() => :read | :write_no_push | :write}
  def declared_access(%Workspace{} = workspace) do
    known =
      case Sources.chosen(workspace) do
        %{choice: :qory} = qory -> qory_workflow_levels(qory)
        _repository -> %{}
      end

    snapshot =
      case declared_snapshot(workspace) do
        %{access: access} -> access
        nil -> %{}
      end

    for name <- declared_workflows(workspace),
        level = Map.get(known, name) || Map.get(snapshot, name),
        into: %{},
        do: {name, level}
  end

  # Transition: the saved workflow is added by hand for a workspace with no snapshot or a
  # snapshot older than its save. Remove it once the snapshot is written wherever a
  # workspace's harness is chosen or saved.
  defp declared_names(workspace, saved) do
    harness =
      case Sources.chosen(workspace) do
        %{choice: :qory} = qory -> qory_workflows(qory)
        _repository -> []
      end

    snapshot =
      case declared_snapshot(workspace) do
        %{names: names} -> names
        nil -> []
      end

    harness ++ snapshot ++ Enum.map(saved, & &1.workflow)
  end

  @doc """
  workflow_declaration/2 is what the workspace's harness declares of the workflow `name`
  (`t:declaration/0`), nil for a name `declared_workflows/1` does not have. `access` is
  the level recorded with the saved workflow where one is, else nil: the level the
  workflow declares in its stack. `reads` is nil, since Qory Apiary does not keep it: nil
  `reads` means any type.
  """
  @spec workflow_declaration(%Workspace{}, String.t()) :: declaration | nil
  def workflow_declaration(%Workspace{} = workspace, name) when is_binary(name) do
    saved = saved_workflows(workspace)

    if name in declared_names(workspace, saved) do
      access =
        saved
        |> Enum.filter(&(&1.workflow == name))
        |> Enum.sort_by(&(not is_nil(&1.target_id)))
        |> Enum.find_value(& &1.access)

      %{name: name, access: access, reads: nil}
    end
  end

  defp saved_workflows(%Workspace{id: id, organisation_id: organisation_id}) do
    Repo.all(
      from s in Stack,
        where: s.organisation_id == ^organisation_id and s.workspace_id == ^id,
        where: not is_nil(s.workflow),
        select: %{workflow: s.workflow, access: s.access, target_id: s.target_id}
    )
  end

  @doc """
  placement_check/3 lists what keeps `document`'s stages from running as placed, stage
  by stage in order, each process's in rank order:

    * `{:missing_workflow, stage_id, name}`: a workflow of the stage's sequence that
      `declared` does not have. That stage does not start until the name is declared
      again or replaced;
    * `{:missing_type, stage_id, type}`: an input's or an output's type that
      `artifact_types` does not have;
    * `{:input_not_output, stage_id, type}`: an input that no earlier stage of its process
      lists as an output, and that Qory Apiary does not write (`Type.input_only/0`).

  `declared` is the workflow names or their declarations (`workflow_declaration/2`);
  `artifact_types`, the type names, or maps with a `name`.
  """
  @spec placement_check(document | Version.t(), [String.t() | declaration], [String.t() | map]) ::
          [finding]
  def placement_check(%Version{document: document}, declared, artifact_types),
    do: placement_check(document, declared, artifact_types)

  def placement_check(%{} = document, declared, artifact_types) do
    declared = Map.new(declared, &declared_entry/1)
    types = MapSet.new(artifact_types, &type_name/1)

    document
    |> processes()
    |> Enum.flat_map(&process_findings(&1["stages"], declared, types))
  end

  # The findings of the stages `stages` of one process, in order (`placement_check/3`).
  defp process_findings(stages, declared, types) do
    stages
    |> Enum.filter(&is_map/1)
    |> Enum.reduce({[], MapSet.new(Type.input_only())}, fn stage, {findings, earlier} ->
      id = stage["id"]
      inputs = Map.get(stage, "inputs", [])
      outputs = Map.get(stage, "outputs", [])
      workflows = workflows(stage)

      missing_workflows =
        for name <- workflows, not is_map_key(declared, name), do: {:missing_workflow, id, name}

      missing_types =
        for type <- Enum.uniq(Enum.map(inputs ++ outputs, & &1["type"])),
            type not in types,
            do: {:missing_type, id, type}

      not_output =
        for type <- Enum.uniq(Enum.map(inputs, & &1["type"])),
            type not in earlier,
            do: {:input_not_output, id, type}

      earlier = Enum.reduce(outputs, earlier, &MapSet.put(&2, &1["type"]))
      {findings ++ missing_workflows ++ missing_types ++ not_output, earlier}
    end)
    |> elem(0)
  end

  defp declared_entry(name) when is_binary(name), do: {name, %{name: name}}
  defp declared_entry(%{name: name} = declaration), do: {name, declaration}

  defp type_name(name) when is_binary(name), do: name
  defp type_name(%{name: name}), do: name
  defp type_name(%{"name" => name}), do: name
end

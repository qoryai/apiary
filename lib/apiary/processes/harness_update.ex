defmodule Apiary.Processes.HarnessUpdate do
  @moduledoc """
  Updates a workspace's process (`Apiary.Processes`) from its harness: the `process.yaml`
  of the harness the workspace takes, at the version its harness choice follows, saved as
  a version of the process.

  ## Update from harness

  `read/2` reads the harness's template at the chosen version and compares it with the
  workspace's current version: the stages (`Apiary.Processes.diff/2`), the artifact
  types the template lists that the workspace does not have, and the stack, where the
  template's differs from the one the workspace's harness choice has. For the Qory
  harness, the template is the one of its stored files at the commit the choice's
  version was at when last read, and is read once where none is stored; for a harness
  repository, it is read as the scope's person reads a source's templates, from the
  module the process came from, or, for a process that came from another harness, the
  one template of the workspace's type the repository has. `save/4` saves it as the
  current version, with the record of the commit as its `template`
  (`Apiary.Processes.save_harness/5`), adds the artifact types the workspace does not
  have, and copies the template's stack. The version replaces every edit saved since:
  nothing is merged. A save turns the switch below on; a save with `trial: true` saves a
  trial, as the Workflows page saves one, adds the artifact types too, and copies no
  stack and leaves the switch as it is, until the trial is made current
  (`Apiary.Processes.make_current/2`), which counts as a Save: it copies the stack then,
  and turns the switch on. Every run that starts after a save runs under the version it
  saved; a run that a machine has goes on under its own.

  ## Keep the process at the latest

  A switch of the workspace, `workspaces.keep_process_latest` (`keep_latest?/1`,
  `set_keep_latest/3`). It applies where the harness follows a branch (`following/1`),
  never to one pinned to a tag or a commit. Until it is set, it is on, and off where
  version 1 is a version of the
  workspace type's default process that an instance admin saved (Instance settings ›
  Workspace types), which counts as a person's saved edit. A person's save of edits
  turns it off (`Apiary.Processes.save/4`). A trial changes it only when it becomes
  current (`Apiary.Processes.make_current/2`): a trial of edits turns it off, and a
  trial saved from the harness turns it on and copies the template's stack.

  While it is on, each later commit of the followed branch is saved as a version, with no
  author, even when the process is unchanged (`follow_all/0`), every five minutes, after
  the refresh of the Qory harness (Apiary.Harnesses.QoryRefresh), and before a run starts
  (`follow_head/3`). For the Qory harness, that is the commit the refresh read; a harness repository is read then, through the
  adapters that link it to the organisation, or as public, as a person's read is
  (`read/2`). No version is saved where the template fails a check: no template of the
  workspace's type, a process that fails `Apiary.Processes.validate/1`, artifact types or
  stage outputs that fail the template check, or a stack that cannot be copied. Where the
  workspace takes the harness its organisation shares, a changed stack is not copied: the
  version is saved with the stack kept, and the log has one line for the workspace. A
  workspace whose current version has no harness commit, as one made with no template, is
  not updated. The feature `workflow_model` must be on.

  ## Who

  `read/2`, `save/4` and `set_keep_latest/3` need `process.edit`, and a save that copies a
  stack also needs `harness.save`. The switch's change leaves one entry of
  `process.edit` in the audit trail, `change` `keep_latest` with `on`.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Apiary.{Access, Artifacts, Audit, Features, Processes, Repo, Stacks}
  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{TemplateTypes, Type}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.Qory
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Processes.{TypeTemplate, Version}
  alias Apiary.Stacks.Sources

  @typedoc """
  The version of the harness an update reads: a branch, a tag or a commit, with its name
  or full id.
  """
  @type harness_version :: {:branch | :tag | :commit, String.t()}

  @typedoc """
  What `read/2` returns, for a page to show and for `save/4`:

    * `source`: `:qory` or `:repository`; `git`, the harness's address;
    * `version`: the version of the harness the choice follows, as read;
    * `commit`: the full id of the commit read;
    * `in_use`: the commit the current version was made from
      (`Apiary.Processes.harness_template/1`), nil for none;
    * `base`: the current version, which the update replaces;
    * `document`: the template's process;
    * `changes`: the differences from `base` to `document` (`Apiary.Processes.diff/2`);
    * `added_types`: the entries of the template's `artifact_types` that the workspace does
      not have, in the template's order: a standard type it does not show, by its name
      alone, and a custom type no custom type of the workspace has the name of;
    * `stack`: `%{from: stack, to: stack}` where the template's stack differs from the
      stack of the workspace's harness choice, else nil;
    * `template`: the record the saved version keeps as its `template`;
    * `levels`: the access level each workflow of the template's stack declares at
      `commit`, by name; for a harness repository, a second read of the source at that
      commit, none where that read fails;
    * `names`: the name each workflow gives, by id: the workspace's
      (Apiary.Stages.workflow_names/1), and for the Qory harness those of the
      template's stack at `commit` over them;
    * `refused`: the errors of `Apiary.Processes.validate/3` with `levels` and the
      workspace's model choices (`Apiary.Processes.workspace_models/2`) for a stage with
      `shared_run: true` whose workflows would run with access levels that one run
      cannot have, or whose model choices do not fit one run, and of a schema of type
      settings that fails a value the workspace's runs can have
      (Apiary.Processes.check_type_settings/2), which a save returns; empty for none.
  """
  @type update :: %{
          source: :qory | :repository,
          git: String.t() | nil,
          version: harness_version,
          commit: String.t(),
          in_use: String.t() | nil,
          base: Version.t(),
          document: Processes.document(),
          changes: [Processes.change()],
          added_types: [map],
          stack: %{from: String.t() | nil, to: String.t()} | nil,
          template: map,
          artifact_types: [map] | nil,
          levels: %{String.t() => :read | :write_no_push | :write},
          names: %{String.t() => String.t()},
          refused: [Processes.error()]
        }

  @typedoc """
  Why `read/2` found nothing to save:

    * `:no_template`: the harness has no template of the workspace's type at that
      version, of the module the process came from; for a process that came from another
      harness, none of the workspace's type;
    * `:several_templates`: for a process that came from another harness, a harness
      repository with more than one template of the workspace's type at that version;
    * `{:qory, failure}`: a read of the Qory harness that failed
      (Apiary.Harnesses.Qory);
    * `{:read, reason}`: a read of a harness repository that failed
      (Apiary.Stacks.Sources.templates/2);
    * `{:not_readable, reason}`: a module whose template failed the checks of the read,
      with the reason (Apiary.Stacks.Sources);
    * `{:types, refusals}`: artifact types, or stage outputs, that fail the template check
      (Apiary.Artifacts.TemplateTypes);
    * `[error]`: a process that fails `Apiary.Processes.validate/1`;
    * a reason of `Apiary.Access`.
  """
  @type reason ::
          :no_template
          | :several_templates
          | {:qory, term}
          | {:read, term}
          | {:not_readable, term}
          | {:types, list}
          | [Processes.error()]
          | Access.reason()

  ## The harness the workspace follows

  @doc """
  following/1 is the branch the workspace's harness follows: `{:qory, branch}` for the
  Qory harness, `{:repository, branch}` for a harness repository; nil for a harness
  pinned to a tag or a commit.
  """
  @spec following(%Workspace{}) :: {:qory | :repository, String.t()} | nil
  def following(%Workspace{} = workspace), do: branch(version(workspace))

  defp branch({choice, {:branch, name}}), do: {choice, name}
  defp branch(_pinned), do: nil

  # The choice of the workspace's harness, `chosen` (Apiary.Stacks.Sources.chosen/1), with
  # its version: for the Qory harness as its row has it
  # (Apiary.Harnesses.Qory.row_version/1), for a harness repository the saved version,
  # else the commit of its pin.
  defp version(%Workspace{} = workspace, chosen \\ nil) do
    case chosen || Sources.chosen(workspace) do
      %{choice: :qory} ->
        organisation = %Organisation{id: workspace.organisation_id}
        {:qory, Qory.row_version(Stacks.workspace_harness(workspace, organisation))}

      %{choice: :repository, version: {kind, name}} when kind in [:branch, :tag, :commit] ->
        {:repository, {kind, name}}

      # A row saved with no version: pinned at a commit, or, saved before versions, a
      # branch by its name; with no `ref`, the commit `HEAD` is at, as a read takes it.
      %{choice: :repository, pin: pin} ->
        cond do
          Qory.commit?(pin) -> {:repository, {:commit, pin}}
          is_binary(pin) -> {:repository, {:branch, pin}}
          true -> {:repository, {:branch, "HEAD"}}
        end
    end
  end

  @doc """
  keep_latest?/1 is whether the switch Keep the process at the latest is on for the
  workspace: the saved value, else on, and off where an instance admin saved version 1
  (the moduledoc). Off for a harness pinned to a tag or a commit, whatever is saved.
  """
  @spec keep_latest?(%Workspace{}) :: boolean
  def keep_latest?(%Workspace{} = workspace) do
    case following(workspace) do
      nil -> false
      {_choice, _branch} -> keep_value(workspace)
    end
  end

  defp keep_value(%Workspace{id: id}) do
    case Repo.one(from w in Workspace, where: w.id == ^id, select: w.keep_process_latest) do
      nil -> not admin_type?(id)
      on? -> on?
    end
  end

  # Whether version 1 of the workspace's process is a version of its workspace type's
  # default process that an instance admin saved (`Apiary.Processes.TypeTemplate`, with
  # an author): its `template` has the type's key and the version's number.
  defp admin_type?(workspace_id) do
    Repo.exists?(
      from v in Version,
        join: t in TypeTemplate,
        on:
          t.type == fragment("?->>'type'", v.template) and
            fragment("?::text", t.number) == fragment("?->>'version'", v.template),
        where: v.workspace_id == ^workspace_id and v.number == 1 and not is_nil(t.author_id)
    )
  end

  @doc """
  set_keep_latest/3 turns the switch Keep the process at the latest on or off for the
  scope's workspace, under `process.edit`, with one audit entry. `{:ok, workspace}`;
  `{:error, :pinned}` for a harness pinned to a tag or a commit, where the switch does not
  apply; or a reason of `Apiary.Access`.
  """
  @spec set_keep_latest(Scope.t(), %Workspace{}, boolean) ::
          {:ok, %Workspace{}} | {:error, :pinned | Access.reason()}
  def set_keep_latest(%Scope{} = scope, %Workspace{} = workspace, on?) when is_boolean(on?) do
    with :ok <- Access.authorize(scope, :"process.edit", workspace) do
      Repo.transact(fn ->
        held =
          Repo.one(from w in Workspace, where: w.id == ^workspace.id, lock: "FOR NO KEY UPDATE")

        cond do
          is_nil(held) ->
            {:error, :not_found}

          is_nil(following(held)) ->
            {:error, :pinned}

          true ->
            {:ok, updated} =
              held |> Ecto.Changeset.change(keep_process_latest: on?) |> Repo.update()

            {:ok, _entry} =
              Audit.record(Repo, scope, :"process.edit", updated, %{
                after: %{keep_process_latest: on?},
                details: %{change: "keep_latest", on: on?}
              })

            {:ok, updated}
        end
      end)
    end
  end

  @doc """
  status/1 is what a page shows of the workspace's harness and its process: the harness
  choice (Apiary.Stacks.Sources.chosen/1: `source`, `git`, `stack`, `shared`), its
  `version` (`t:harness_version/0`), the branch it follows (`following`, nil for a
  pinned version), `keep_latest` (`keep_latest?/1`, nil where the switch does not apply),
  the current version's `number` and the commit it was made from (`in_use`, nil for
  none), and `head`, the commit the Qory harness's version was at when last read, nil
  before a read and for a harness repository, which is read only when a person reads it
  (`read/2`).
  """
  @spec status(%Workspace{}) :: %{
          source: :qory | :repository,
          git: String.t() | nil,
          stack: String.t() | nil,
          shared: boolean,
          version: harness_version,
          following: String.t() | nil,
          keep_latest: boolean | nil,
          number: pos_integer,
          in_use: String.t() | nil,
          head: String.t() | nil
        }
  def status(%Workspace{} = workspace) do
    chosen = Sources.chosen(workspace)
    {source, version} = harness = version(workspace, chosen)
    current = Processes.current(workspace)
    branch = with {_source, name} <- branch(harness), do: name

    %{
      source: source,
      git: chosen.git,
      stack: chosen.stack,
      shared: chosen.shared,
      version: version,
      following: branch,
      keep_latest: if(branch, do: keep_value(workspace)),
      number: current.number,
      in_use: in_use(current, chosen),
      head: if(source == :qory, do: Qory.version_commit(version))
    }
  end

  # The commit `version` was made from, where it is a commit of the harness `chosen`.
  defp in_use(version, chosen) do
    template = Processes.harness_template(version)
    if same_harness?(template, chosen), do: template["commit"]
  end

  defp same_harness?(%{"source" => "qory", "git" => git}, %{choice: :qory}), do: git == Qory.git()

  defp same_harness?(%{"source" => "repository", "git" => git}, %{choice: :repository, git: git})
       when is_binary(git),
       do: true

  defp same_harness?(_template, _chosen), do: false

  ## Update from harness

  @doc """
  read/2 reads the harness of the scope's workspace and compares it with its current
  version, under `process.edit` (the moduledoc): `{:ok, update}` (`t:update/0`), or
  `{:error, reason}` (`t:reason/0`). A harness repository is read through its adapters
  or as public, as one of the scope's person's reads (Apiary.Stacks.Sources), so a page
  runs it outside its process.
  """
  @spec read(Scope.t(), %Workspace{}) :: {:ok, update} | {:error, reason}
  def read(%Scope{} = scope, %Workspace{} = workspace) do
    with :ok <- Access.authorize(scope, :"process.edit", workspace) do
      workspace = Repo.get!(Workspace, workspace.id)
      chosen = Sources.chosen(workspace)
      base = Processes.current(workspace)

      case version(workspace, chosen) do
        {:qory, version} -> read_qory(workspace, chosen, base, version)
        {:repository, version} -> read_repository(scope, workspace, chosen, base, version)
      end
    end
  end

  defp read_qory(workspace, chosen, base, version) do
    with {:ok, commit} <- qory_commit(version),
         {:ok, template} <- qory_template(workspace, commit),
         :ok <- types_check(template),
         :ok <- Processes.validate(template.process) do
      {:ok, update(workspace, chosen, base, version, commit, template, :qory)}
    end
  end

  # The stored commit of `version`, else the commit a read of it returns now.
  defp qory_commit(version) do
    case Qory.version_commit(version) do
      commit when is_binary(commit) ->
        {:ok, commit}

      nil ->
        case Qory.read(version) do
          {:ok, commit} -> {:ok, commit}
          {:error, failure} -> {:error, {:qory, failure}}
        end
    end
  end

  defp qory_template(%Workspace{type: type} = workspace, commit) do
    module = Domain.definition(Domain.for_workspace(workspace)).template

    case Qory.template(commit, module) do
      %{type: ^type} = template -> {:ok, Map.put(template, :module, module)}
      _none -> {:error, :no_template}
    end
  end

  defp types_check(template) do
    case TemplateTypes.check(template) do
      :ok -> :ok
      {:error, refusals} -> {:error, {:types, refusals}}
    end
  end

  defp read_repository(scope, workspace, chosen, base, version) do
    in_use = Processes.harness_template(base)

    with {:ok, source, _stack} <- chosen_source(workspace),
         {:ok, %{commit: commit} = read} <- templates(scope, source),
         {:ok, template} <- repository_template(read, in_use, chosen, workspace.type),
         {:ok, levels} <- levels_at(scope, source, commit, template) do
      {:ok, update(workspace, chosen, base, version, commit, template, :repository, levels)}
    end
  end

  # The access level each workflow of the template's stack declares at `commit`, the
  # commit the update reads: a second read of the source, as the scope's person, pinned to
  # that commit and narrowed to that stack (`Apiary.Stacks.Sources.read/2`); of every
  # stack for a template with none. A read that fails gives no levels: the update goes on,
  # and the claim ends a run whose stage's workflows would run with access levels that one
  # run cannot have (`Apiary.Dispatches.Handover`).
  defp levels_at(scope, source, commit, template) do
    stack = Map.get(template, :stack)
    narrowing = if is_binary(stack), do: %{"stack" => stack}, else: %{}

    case Sources.read(scope, %{source | ref: commit, narrowing: narrowing}) do
      {:ok, stacks} -> {:ok, Sources.levels_of(stacks, stack)}
      {:error, _reason} -> {:ok, %{}}
    end
  end

  # The template of the read: of the module the process came from, where it came from
  # this harness; else the one template of the workspace's type, for a process that came
  # from another harness: `:no_template` where the read has none of that type, and
  # `:several_templates` where it has more than one.
  defp repository_template(read, in_use, chosen, type) do
    if same_harness?(in_use, chosen),
      do: module_template(read, in_use["module"], type),
      else: type_template(read, type)
  end

  defp type_template(read, type) do
    case Enum.filter(read.templates, &(&1.type == type)) do
      [template] -> {:ok, template}
      [] -> {:error, :no_template}
      _several -> {:error, :several_templates}
    end
  end

  defp chosen_source(workspace) do
    case Sources.chosen_source(workspace) do
      {:ok, source, stack} -> {:ok, %{source | narrowing: %{}}, stack}
      {:error, reason} -> {:error, {:read, reason}}
    end
  end

  defp templates(scope, source) do
    case Sources.templates(scope, source) do
      {:ok, read} -> {:ok, read}
      {:error, reason} -> {:error, {:read, reason}}
    end
  end

  defp module_template(read, module, type) do
    case Enum.find(read.templates, &(&1.module == module)) do
      %{type: ^type} = template ->
        {:ok, template}

      %{} ->
        {:error, :no_template}

      nil ->
        case Enum.find(read.not_readable, &(&1.module == module)) do
          %{reason: reason} -> {:error, {:not_readable, reason}}
          nil -> {:error, :no_template}
        end
    end
  end

  defp update(
         workspace,
         chosen,
         base,
         version,
         commit,
         template,
         source,
         levels \\ nil
       ) do
    levels = levels || levels(workspace, source, commit, template)

    %{
      levels: levels,
      names: names(workspace, source, commit, template),
      refused:
        refused(workspace, template.process, levels) ++
          type_settings_refused(workspace, template),
      source: source,
      git: chosen.git,
      version: version,
      commit: commit,
      in_use: in_use(base, chosen),
      base: base,
      document: template.process,
      changes: Processes.diff(base.document, template.process),
      added_types: added_types(workspace, template.artifact_types),
      stack: if(chosen.stack != template.stack, do: %{from: chosen.stack, to: template.stack}),
      artifact_types: template.artifact_types,
      template: record(source, chosen, version, commit, template)
    }
  end

  # The record of the harness `chosen` at `commit`, with its `template`
  # (`Apiary.Processes.harness_template/1`).
  defp record(source, chosen, {kind, name}, commit, template) do
    Processes.with_type_entries(
      %{
        "source" => Atom.to_string(source),
        "git" => if(source == :qory, do: Qory.git(), else: chosen.git),
        "commit" => commit,
        "module" => template.module,
        "stack" => template.stack,
        "type" => template.type,
        "version" => nil,
        "ref_kind" => Atom.to_string(kind),
        "ref" => name
      },
      template
    )
    |> Processes.with_type_settings(template)
  end

  # The error of a schema of type settings in `template` that fails a value the
  # workspace's runs can have, which a save returns (`Processes.check_type_settings/2`).
  defp type_settings_refused(workspace, template) do
    case Processes.check_type_settings(workspace, Map.get(template, :type_settings)) do
      :ok -> []
      {:error, errors} -> errors
    end
  end

  # The access level each workflow of the harness declares (`t:update/0`), where the read
  # gave none: for a harness repository, the switch's update, which saves without them.
  defp levels(_workspace, :qory, commit, template),
    do: Qory.workflow_levels(commit, Map.get(template, :stack))

  defp levels(workspace, :repository, _commit, _template),
    do: Processes.declared_access(workspace)

  defp names(workspace, :qory, commit, template),
    do:
      Map.merge(
        Apiary.Stages.workflow_names(workspace),
        Qory.workflow_names(commit, Map.get(template, :stack))
      )

  defp names(workspace, :repository, _commit, _template),
    do: Apiary.Stages.workflow_names(workspace)

  # The errors of a stage with `shared_run: true` whose workflows would run with different
  # access under `levels`, or whose model choices in the workspace do not fit one run, as a
  # save returns them (`t:update/0`).
  defp refused(workspace, document, levels) do
    models = Processes.workspace_models(workspace, document)

    case Processes.validate(document, levels, models) do
      :ok ->
        []

      {:error, errors} when is_list(errors) ->
        Enum.filter(
          errors,
          &(match?(%{error: :shared_run_differs, detail: {:access, _, _, _}}, &1) or
              &1.error in [:model_choice_missing, :too_many_providers, :session_key_missing])
        )

      {:error, _reason} ->
        []
    end
  end

  # The entries of `listed` the workspace does not have (`t:update/0`).
  defp added_types(_workspace, nil), do: []

  defp added_types(%Workspace{} = workspace, listed) when is_list(listed) do
    types = Artifacts.all_types(workspace)
    shown = for %Type{standard: true, shown: true, name: name} <- types, do: name
    custom = for %Type{standard: false, name: name} <- types, do: name
    standard = Type.standard_names()

    Enum.filter(listed, fn %{"name" => name} = entry ->
      if name_alone?(entry) and name in standard,
        do: name not in shown,
        else: name not in standard and name not in custom
    end)
  end

  @doc """
  save/4 saves `update`, from `read/2`, as a version of the scope's workspace (the
  moduledoc), in one transaction: the version (`Apiary.Processes.save_harness/5`), the
  artifact types the workspace does not have, each with its audit entry, and, unless
  `opts` has `trial: true`, the template's stack, under `harness.save` too, and the switch
  Keep the process at the latest turned on. `{:ok, version}`; `{:error, :stale}` where
  the current version is no longer the one `update` compared with;
  `{:error, :choice_changed}` where the workspace's harness choice is no longer the one
  `update` was read from; `{:error, :shared}` for a stack
  to copy into the harness the organisation shares; `{:error, {:types, {:invalid,
  name}}}` for a custom type whose insert fails, with its name; or the errors of
  `Apiary.Processes.save_harness/5`.
  """
  @spec save(Scope.t(), %Workspace{}, update, keyword) ::
          {:ok, Version.t()} | {:error, term}
  def save(%Scope{} = scope, %Workspace{} = workspace, %{} = update, opts \\ []) do
    trial? = Keyword.get(opts, :trial, false)
    models = Processes.workspace_models(workspace, update.document)

    save_update(
      scope,
      workspace,
      update,
      trial?,
      &keep_on/1,
      {Map.get(update, :levels, %{}), models}
    )
  end

  # The save of `update`; `after_save`, called with the workspace held, for the switch:
  # turned on by a person's save, and checked still on by the switch's update. A person's
  # save checks the stages with `shared_run: true` against the harness's `levels` and the
  # workspace's model choices, `models`, as the Workflows page's save does; the switch's
  # update checks neither, and the claim ends a run whose stage's workflows would run
  # with access levels that one run cannot have, or whose model choices do not fit one run
  # (`Apiary.Dispatches.Handover`).
  defp save_update(scope, workspace, update, trial?, after_save, checks \\ {%{}, nil}) do
    {levels, models} = checks

    Repo.transact(fn ->
      with {:ok, version} <-
             Processes.save_harness(
               scope,
               workspace,
               update.document,
               with_added(workspace, update),
               trial: trial?,
               based_on: update.base,
               levels: levels,
               models: models
             ),
           held = Repo.get!(Workspace, workspace.id),
           :ok <- same_choice(held, update),
           :ok <- if(trial?, do: :ok, else: after_save.(held)),
           :ok <- add_types(scope, held, update.artifact_types),
           :ok <- if(trial?, do: :ok, else: copy_stack(scope, held, update.stack)) do
        {:ok, version}
      end
    end)
  end

  # The harness choice `update` was read from is still the workspace's: its choice, its
  # address and its version, under the lock of the choice's saves
  # (`Apiary.Stacks.Sources.hold_saves/1`), so a choice saved between the read and the
  # save gets neither the process nor the stack of the harness read before it.
  defp same_choice(workspace, update) do
    :ok = Sources.hold_saves(workspace)
    chosen = Sources.chosen(workspace)

    if version(workspace, chosen) == {update.source, update.version} and
         chosen.git == update.git,
       do: :ok,
       else: {:error, :choice_changed}
  end

  # The record the version keeps, with `added_types`, the names of the artifact types the
  # save adds, where it adds any, for the version's History.
  defp with_added(workspace, %{template: template, artifact_types: listed}) do
    case added_types(Repo.get!(Workspace, workspace.id), listed) do
      [] -> template
      added -> Map.put(template, "added_types", Enum.map(added, & &1["name"]))
    end
  end

  # Whether `entry` is a name alone, or a name with only `audience` beside it, as no row of
  # a type has `audience` (`Apiary.Processes.agent_types/1`). An entry with `withdrawable`
  # beside the name is not, though it has no definition either, as before `audience`.
  defp name_alone?(entry), do: map_size(Map.delete(entry, "audience")) == 1

  defp add_types(scope, workspace, listed) do
    case added_types(workspace, listed) do
      [] ->
        :ok

      added ->
        {standard, custom} = Enum.split_with(added, &name_alone?/1)

        with :ok <-
               Artifacts.show_template_types(scope, workspace, Enum.map(standard, & &1["name"])) do
          Enum.reduce_while(custom, :ok, fn entry, :ok ->
            case Artifacts.insert_template_type(scope, workspace, entry) do
              {:ok, _type} -> {:cont, :ok}
              {:error, _changeset} -> {:halt, {:error, {:types, {:invalid, entry["name"]}}}}
            end
          end)
        end
    end
  end

  @doc false
  # copy_template_stack/3 copies the stack of `template`, a trial's template, to the
  # scope's workspace, where its harness choice has another stack, as `save/4` copies a
  # stack: under `harness.save`, and `{:error, :shared}` for the harness the organisation
  # shares. First, under the lock of the choice's saves, it checks that the choice is
  # still the one the template was read from, its harness and its version:
  # `{:error, :choice_changed}` where it is not. `Apiary.Processes.make_current/2` calls
  # it, in its transaction, for a trial saved from the harness. `:ok`, or the error.
  @spec copy_template_stack(Scope.t(), %Workspace{}, map) :: :ok | {:error, term}
  def copy_template_stack(%Scope{} = scope, %Workspace{} = workspace, %{} = template) do
    :ok = Sources.hold_saves(workspace)
    chosen = Sources.chosen(workspace)

    cond do
      not same_harness?(template, chosen) or
          version(workspace, chosen) != template_version(template) ->
        {:error, :choice_changed}

      not is_binary(template["stack"]) or template["stack"] == chosen.stack ->
        :ok

      true ->
        copy_stack(scope, workspace, %{from: chosen.stack, to: template["stack"]})
    end
  end

  # The harness version a template was read at, in the form `version/2` returns for a
  # choice.
  defp template_version(%{"source" => source, "ref_kind" => kind, "ref" => ref})
       when source in ["qory", "repository"] and kind in ["branch", "tag", "commit"] and
              is_binary(ref),
       do: {String.to_existing_atom(source), {String.to_existing_atom(kind), ref}}

  defp template_version(_template), do: nil

  defp copy_stack(_scope, _workspace, nil), do: :ok

  defp copy_stack(scope, workspace, %{to: stack}) do
    with :ok <- stack_access(scope, workspace),
         do: Sources.put_template_stack(scope, workspace, stack)
  end

  defp stack_access(%Scope{instance: true, user: nil}, _workspace), do: :ok
  defp stack_access(scope, workspace), do: Access.authorize(scope, :"harness.save", workspace)

  defp keep_on(%Workspace{id: id}) do
    {1, _rows} =
      Repo.update_all(from(w in Workspace, where: w.id == ^id), set: [keep_process_latest: true])

    :ok
  end

  # A person's save of edits that came first, which the lock of the save waited for,
  # turned the switch off.
  defp still_on(%Workspace{keep_process_latest: false}), do: {:error, :stopped}
  defp still_on(%Workspace{}), do: :ok

  ## The switch's updates

  @doc """
  follow_all/0 saves a version of each workspace whose switch Keep the process at the
  latest is on and whose harness follows a branch, where the branch is at another commit
  than the commit of its current version (the moduledoc): for the Qory harness, as last
  read; for a harness repository, as read now.
  The refresh of the Qory harness calls it after its reads
  (Apiary.Harnesses.QoryRefresh), as the instance. A workspace whose update fails its
  checks, fails, or raises, is one line in the log, and is tried again at the next
  refresh; the workspaces after it are updated all the same.
  `:ok`.
  """
  @spec follow_all() :: :ok
  def follow_all do
    if Features.on?(:workflow_model) do
      Enum.each(candidates(), &follow_one/1)
    end

    :ok
  end

  # One workspace's update, whose failure, or raise, is one line in the log, so the
  # workspaces after it are updated at the same refresh.
  defp follow_one(workspace) do
    case follow(workspace) do
      {:ok, _version_or_none} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "the process was not updated from the harness workspace=#{workspace.id} " <>
            "reason=#{inspect(reason)}"
        )
    end
  rescue
    exception ->
      Logger.error(
        "the process was not updated from the harness workspace=#{workspace.id} " <>
          "error=#{inspect(exception.__struct__)} message=#{inspect(Exception.message(exception))}"
      )
  end

  # The workspaces in use whose switch is not turned off.
  defp candidates do
    Repo.all(
      from w in Workspace,
        join: o in Organisation,
        on: o.id == w.organisation_id,
        where: is_nil(w.deletion_marked_at) and is_nil(o.deletion_marked_at),
        where: is_nil(w.keep_process_latest) or w.keep_process_latest,
        order_by: w.inserted_at
    )
  end

  @doc false
  # follow/1 updates `workspace` from its harness where its switch is on and the branch
  # moved (`follow_all/0`): `{:ok, version}`, `{:ok, nil}` where nothing is due, or
  # `{:error, reason}`.
  @spec follow(%Workspace{}) :: {:ok, Version.t() | nil} | {:error, term}
  def follow(%Workspace{} = workspace) do
    with {source, branch} <- following(workspace),
         true <- keep_latest?(workspace) do
      follow(source, workspace, branch)
    else
      _nothing_due -> {:ok, nil}
    end
  end

  @doc false
  # follow_head/3 updates `workspace` as `follow/1` does, before a run of it starts, where
  # its harness, at `git`, follows a branch that is at `head`, the commit the claim read
  # (Apiary.Dispatches.HarnessReads), and its process is not from that commit. A failure is
  # one line in the log. `:ok`.
  @spec follow_head(%Workspace{}, String.t(), String.t()) :: :ok
  def follow_head(%Workspace{} = workspace, git, head) when is_binary(head) do
    with true <- Features.on?(:workflow_model),
         true <- Sources.chosen(workspace).git == git,
         {source, branch} <- following(workspace),
         true <- Processes.harness_template(Processes.current(workspace))["commit"] != head do
      if source == :qory and Qory.head({:branch, branch}) != head,
        do: Qory.read({:branch, branch})

      follow_one(workspace)
    else
      _nothing_due -> :ok
    end
  end

  @doc false
  # head_record/3 is the harness record (`Apiary.Processes.run_record/1`) of `head`, the
  # commit a claim read of the harness of `workspace`, at `git`, for a run whose process
  # version came from another commit of it: a process that is fixed, a trial, or one whose
  # newest one fails its checks. Nil where `head` has no template the process came from,
  # or one whose artifact types fail their check.
  @spec head_record(%Workspace{}, String.t(), String.t()) :: map | nil
  def head_record(%Workspace{} = workspace, git, head) when is_binary(head) do
    chosen = Sources.chosen(workspace)
    base = Processes.current(workspace)
    in_use = Processes.harness_template(base)

    with true <- chosen.git == git and same_harness?(in_use, chosen),
         false <- in_use["commit"] == head && in_use,
         {source, {kind, name}} <- version(workspace, chosen),
         nil <- kept_record(source, workspace, head, in_use),
         {:ok, template} <- head_template(source, workspace, in_use, head),
         :ok <- types_check(template) do
      record(source, chosen, {kind, name}, head, template)
    else
      {:kept, record} -> record
      %{"commit" => ^head} -> in_use
      _none -> nil
    end
  end

  # The record of a harness repository's commit `head` that an earlier run of the workspace
  # keeps, so a commit is read once; the Qory harness's files are stored.
  defp kept_record(:qory, _workspace, _head, _in_use), do: nil

  defp kept_record(:repository, %Workspace{id: id}, head, in_use) do
    record =
      Repo.one(
        from r in DispatchRun,
          where: r.workspace_id == ^id,
          where: fragment("?->>'commit'", r.harness_record) == ^head,
          where: fragment("?->>'git'", r.harness_record) == ^in_use["git"],
          where: fragment("?->>'module'", r.harness_record) == ^in_use["module"],
          order_by: [desc: r.inserted_at],
          limit: 1,
          select: r.harness_record
      )

    if record, do: {:kept, record}
  end

  defp head_template(:qory, workspace, _in_use, head), do: qory_template(workspace, head)

  defp head_template(:repository, workspace, in_use, head) do
    with {:ok, source, _stack} <- chosen_source(workspace),
         {:ok, read} <- templates(instance_scope(workspace), %{source | ref: head}),
         do: module_template(read, in_use["module"], workspace.type)
  end

  # The Qory harness: the commit the refresh read the branch at, from its stored files.
  defp follow(:qory, workspace, branch) do
    with head when is_binary(head) <- Qory.head({:branch, branch}),
         base = Processes.current(workspace),
         %{"source" => "qory", "commit" => in_use} when in_use != head <-
           Processes.harness_template(base),
         {:ok, template} <- qory_template(workspace, head) do
      update_to(workspace, base, {branch, head}, template, :qory)
    else
      {:error, reason} -> {:error, reason}
      _nothing_due -> {:ok, nil}
    end
  end

  # A harness repository: read through the adapters that link it to the organisation, or
  # as public, as a person's read on the Harness page reads it (`read/2`), with the
  # instance's scope. The read returns the branch's newest commit; a version is saved where
  # it differs from the commit of the current version, from the module the process came
  # from.
  defp follow(:repository, workspace, branch) do
    base = Processes.current(workspace)
    in_use = Processes.harness_template(base)

    if same_harness?(in_use, Sources.chosen(workspace)) do
      with {:ok, source, _stack} <- chosen_source(workspace),
           {:ok, %{commit: head} = read} <- templates(instance_scope(workspace), source) do
        if head == in_use["commit"] do
          {:ok, nil}
        else
          with {:ok, template} <- module_template(read, in_use["module"], workspace.type),
               do: update_to(workspace, base, {branch, head}, template, :repository)
        end
      end
    else
      {:ok, nil}
    end
  end

  defp update_to(workspace, base, {branch, head}, template, source) do
    chosen = Sources.chosen(workspace)

    with :ok <- types_check(template),
         :ok <- Processes.validate(template.process) do
      update =
        workspace
        |> update(chosen, base, {:branch, branch}, head, template, source)
        |> shared_stack(workspace, chosen)

      save_update(instance_scope(workspace), workspace, update, false, &still_on/1)
    end
  end

  # The instance's scope in the workspace, with the refresh as its origin: the switch's
  # update, which no person starts.
  defp instance_scope(workspace) do
    organisation = Repo.get!(Organisation, workspace.organisation_id)

    organisation
    |> Scope.for_instance(workspace)
    |> Scope.put_origin(%{worker: "Apiary.Harnesses.QoryRefresh"})
  end

  # The switch's update copies no stack into the harness the organisation shares, which
  # every workspace that takes it uses: it saves the process, keeps the stack, and logs
  # one line for the workspace.
  defp shared_stack(%{stack: %{from: from, to: to}} = update, workspace, %{shared: true}) do
    Logger.warning(
      "the process was updated from the harness without its stack, because the " <>
        "organisation shares the harness workspace=#{workspace.id} stack=#{from} " <>
        "harness_stack=#{to}"
    )

    %{update | stack: nil}
  end

  defp shared_stack(update, _workspace, _chosen), do: update
end

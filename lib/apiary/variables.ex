defmodule Apiary.Variables do
  @moduledoc """
  A workspace's variables: names and values for a run's process, set for the workspace or
  for one of its repositories (a target), resolved for each holder by
  `Apiary.Variables.Resolution`. A run receives them, a prebuild excepted: when its claim registers it, the
  variables its workspace and target resolve to (`for_run/2`) are stored with it and
  sent in its run configuration's `variables`, as they are then. A later change reaches
  the next run.

  ## Levels and locks

  A variable is at a level (`Apiary.Variables.Variable`): the workspace's, which every
  repository of it takes, or a repository's, which overrides the workspace's for that
  repository. Above the workspace an edition may keep a further level
  (`Apiary.Policy.Above`, its `variables`, read whether or not the level has a security
  policy), which the core resolves first and never stores. A level **locks** a name
  against the levels below it: a locked name is set by no level below. Only the
  workspace's variables are locked here; the level above locks its variables.

  ## Refused on save

    * a name that breaks the rule, `^[A-Za-z_][A-Za-z0-9_]{0,127}$`, or a value over 4096
      bytes, or with a NUL, a carriage return or a line feed;
    * a name beginning `QORY_`, whatever its case, at every level: "names beginning QORY_
      are reserved for Forager" (`Apiary.Variables.Denied.refused?/1`); any other name on
      Forager's deny list is saved, and the page warns (`Apiary.Variables.Denied.left_out?/1`):
      a run is given no variable of such a name (`for_run/2`);
    * a name beginning `AGENT_`, the prefix of the variables the agent reads
      (`Apiary.Variables.Agent`), at every level, with nothing after the prefix: "needs a
      name after AGENT_"; with a digit after it: "must continue after AGENT_ with a letter
      or _"; or with a name reserved for Forager after it, such as `AGENT_QORY_X`: "names
      beginning AGENT_QORY_ are reserved for Qory". An `AGENT_` name whose name without the
      prefix is on Forager's deny list, such as `AGENT_GITHUB_TOKEN`, is saved, the page
      warns, and a run is given no variable of it (`Apiary.Variables.Agent.left_out?/1`);
    * a name the level already sets, compared without case;
    * a name a level above locks;
    * a name that differs only in case from one set elsewhere in a chain it is in: for a
      workspace's, at the level above and in any repository of the workspace; for a
      repository's, at the level above and in the workspace;
    * a change that would leave any holder it reaches over the limits of a run, 126
      names or 64 KiB of names and values (`Apiary.Variables.Resolution.check_limits/1`).
      The holders are checked where the change leaves them, so one already over the
      limits refuses it too; except a deletion, which is refused only when it makes a
      holder larger, in names or in bytes, and leaves it over a limit, so deletions that
      shrink a holder, and grow no other past a limit, can bring it back under them. A
      deletion can make a holder larger: the larger value the deleted override hid, the
      workspace's or the level above's, or the values a deleted lock set aside.

  A lock set on a name that repositories already set is saved: the lock wins, and their
  values are set aside (`ignored` in the resolution), as they are for a lock the
  level above sets after them. An unlock gives them back, and so does deleting the locked
  variable, whose lock goes with it.

  The edition writes the level above's variables, and checks a change of them against
  the workspaces below with `check_above/2`: another spelling of a name, and the limits
  of every holder, as a save here is checked.

  ## Who, and the trail

  Reading is `variable.read`, every member; every change is `variable.edit`, owners and
  admins, asked of the workspace or the repository for a new variable and of the variable
  for a change to it. Every change leaves one `variable.edit` entry in its transaction,
  the variable its subject, by name, never by value: `details.change` is `created`,
  `updated`, `locked`, `unlocked` or `deleted`, with the name, the level and, for a
  repository's, its target id; a change of the value says only that it changed.

  A write locks the scope's organisation `FOR SHARE`, then the workspace's row
  `FOR NO KEY UPDATE`, then reads the membership again, so two writes to one workspace's
  variables take turns, and the checks across levels see every write before them.
  """

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, warn: false

  alias Apiary.{Access, Audit, Features, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Policy.Above
  alias Apiary.Runs.Target
  alias Apiary.Variables.{Agent, Denied, Resolution, Variable}

  @typedoc "Whose variables: the workspace's, or a repository's (a target)."
  @type holder :: :workspace | Target.t()

  @typedoc "Why a change is refused: the reasons of `Apiary.Access`, or what is wrong with it."
  @type refusal :: Access.reason() | Ecto.Changeset.t()

  ## Reading

  @doc """
  list_variables/2 is the variables `holder` sets itself, by name without case: the
  workspace's, or the repository's. `{:ok, variables}`, for a reader who may
  `variable.read`; else `{:error, reason}`, `:not_found` where the `secrets` feature is
  off or for a repository the workspace does not have.
  """
  @spec list_variables(Scope.t(), holder) :: {:ok, [Variable.t()]} | {:error, Access.reason()}
  def list_variables(%Scope{} = scope, holder) do
    with :ok <- may_read(scope),
         {:ok, target} <- target(scope, holder) do
      {:ok, own_variables(scope, target || :workspace)}
    end
  end

  @doc """
  get_variable/2 is the scope's workspace's variable with the row id `id`, of the
  workspace or of a repository: `{:ok, variable}`, for a reader who may `variable.read`;
  else `{:error, reason}`, `:not_found` for a variable the workspace does not have.
  """
  @spec get_variable(Scope.t(), term) :: {:ok, Variable.t()} | {:error, Access.reason()}
  def get_variable(%Scope{} = scope, id) do
    with :ok <- may_read(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %Variable{} = variable <- Repo.one(from v in variables(scope), where: v.id == ^id) do
      {:ok, variable}
    else
      {:error, reason} when reason in [:forbidden, :not_found] -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  resolve/2 is `holder`'s resolution (`Apiary.Variables.Resolution`): the values in force
  for its runs, with which level set and which locked each, for the pages; its `values/1`
  maps each name to its value. `{:ok, resolution}`, for a reader who may `variable.read`;
  else `{:error, reason}`.
  """
  @spec resolve(Scope.t(), holder) :: {:ok, Resolution.t()} | {:error, Access.reason()}
  def resolve(%Scope{} = scope, holder) do
    with :ok <- may_read(scope),
         {:ok, target} <- target(scope, holder) do
      {:ok, Resolution.resolve(chain(scope, scope.workspace, target || :workspace))}
    end
  end

  @doc """
  for_run/2 is the variables a run of `workspace` receives, `%{NAME => value}`: the
  resolution (`Apiary.Variables.Resolution`) of the chain of `target`, a repository of the
  workspace, or of the workspace's level alone for nil, with no person's scope, and
  without the names Forager leaves out of a run (`Apiary.Variables.Denied.left_out?/1`),
  nor the `AGENT_` names whose name without the prefix is one of them
  (`Apiary.Variables.Agent.left_out?/1`). Every other name is as typed, `AGENT_` included:
  in a walled run, Forager gives the agent only the `AGENT_` names, without the prefix.
  The chain is the one `resolve/2` reads: the level above the workspace, where the
  edition keeps one, the workspace, and the repository.

  Empty while the `secrets` feature is off. The claim that registers a run reads it once,
  and refuses a run that is not a prebuild and has more than the run configuration takes: 126 names, or
  64 KiB of names and values. A prebuild gets none of these variables: its image is shared
  by the organisation's workspaces, so it holds no workspace's value.
  """
  @spec for_run(%Workspace{}, Target.t() | nil) :: %{String.t() => String.t()}
  def for_run(%Workspace{} = workspace, target \\ nil) do
    if Features.on?(:secrets) do
      workspace
      |> chain(workspace, target || :workspace)
      |> Resolution.resolve()
      |> Map.fetch!(:entries)
      |> Enum.reject(&(Denied.left_out?(&1.name) or Agent.left_out?(&1.name)))
      |> Map.new(&{&1.name, &1.value})
    else
      %{}
    end
  end

  @doc """
  repository_overrides/1 is, for each name the workspace's chain sets (the level above and
  the workspace), the repositories that set it too, as each repository's resolution has
  it: `:own` for a repository whose own value is in force in place of the workspace's,
  `:ignored` for one whose value a lock above it sets aside. `{:ok, overrides}`, keyed by
  the name without case, each list of `%{target: target, state: state}` by the target's
  system and path, for a reader who may `variable.read`; else `{:error, reason}`.

  Two queries however many repositories the workspace has: the workspace's chain, and
  every variable a repository sets, with its target.
  """
  @spec repository_overrides(Scope.t()) ::
          {:ok, %{String.t() => [%{target: Target.t(), state: :own | :ignored}]}}
          | {:error, Access.reason()}
  def repository_overrides(%Scope{} = scope) do
    with :ok <- may_read(scope) do
      base = chain(scope, scope.workspace, :workspace)

      keys =
        base |> Resolution.resolve() |> Map.get(:entries) |> MapSet.new(&String.downcase(&1.name))

      own =
        Repo.all(
          from v in variables(scope),
            join: t in Target,
            on: t.id == v.target_id,
            where: not is_nil(v.target_id),
            order_by: [asc: t.system, asc: t.path, asc: t.id],
            select: {t, v}
        )

      overrides =
        own
        |> Enum.chunk_by(fn {target, _variable} -> target.id end)
        |> Enum.flat_map(fn [{target, _} | _] = rows ->
          resolution = Resolution.resolve(base ++ [{:target, Enum.map(rows, &elem(&1, 1))}])

          for %{name: name} = entry <- resolution.entries,
              String.downcase(name) in keys,
              state <- List.wrap(override_state(entry)),
              do: {String.downcase(name), %{target: target, state: state}}
        end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      {:ok, overrides}
    end
  end

  defp override_state(%{set_by: :target}), do: :own

  defp override_state(%{ignored: ignored}),
    do: if(:target in ignored, do: :ignored)

  defp may_read(%Scope{workspace: %Workspace{} = workspace} = scope),
    do: Access.authorize(scope, :"variable.read", workspace)

  defp may_read(_scope), do: {:error, :not_found}

  # The variables `holder` sets itself, unasked: for the writes, which have asked, and
  # for `check_above/2`, whose caller has.
  defp own_variables(source, holder) do
    Repo.all(
      from v in level(variables(source), holder),
        order_by: [asc: fragment("lower(?)", v.name), asc: v.id]
    )
  end

  @doc "change_variable/2 is the changeset of a variable, for a form."
  @spec change_variable(Variable.t(), map) :: Ecto.Changeset.t()
  def change_variable(%Variable{} = variable, attrs \\ %{}),
    do: Variable.changeset(variable, attrs)

  # The variables of the scope's workspace, or of a workspace a caller has locked
  # (`check_above/2`), at every level.
  defp variables(%Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{id: workspace_id}
       }),
       do: variables(organisation_id, workspace_id)

  defp variables(%Workspace{organisation_id: organisation_id, id: workspace_id}),
    do: variables(organisation_id, workspace_id)

  defp variables(organisation_id, workspace_id) do
    from v in Variable,
      where: v.organisation_id == ^organisation_id and v.workspace_id == ^workspace_id
  end

  defp level(query, holder) when holder in [:workspace, nil],
    do: where(query, [v], is_nil(v.target_id))

  defp level(query, %Target{id: target_id}), do: where(query, [v], v.target_id == ^target_id)

  # The levels of `holder`'s chain, from the top down, as `Resolution.resolve/1` takes them.
  # The level above counts whatever its `policy` says: one with variables and no policy
  # is still the top of every chain.
  defp chain(scope, workspace, holder), do: levels(scope, above_variables(workspace), holder)

  # The same under `above`, the level above's variables as given: as they are, or as a
  # change of them would leave them (`check_above/2`).
  defp levels(source, above, holder) do
    own =
      case holder do
        %Target{} = target -> [{:target, own_variables(source, target)}]
        _workspace -> []
      end

    [{:above, above}, {:workspace, own_variables(source, :workspace)}] ++ own
  end

  ## Writing

  @doc """
  create_variable/3 sets a new variable at `holder`'s level (`variable.edit`): `attrs` has
  `name`, `value`, and, for the workspace's, `locked`. `{:ok, variable}`, or
  `{:error, refusal}`, a changeset with the reason on `name`, `value` or `locked`.
  """
  @spec create_variable(Scope.t(), holder, map) :: {:ok, Variable.t()} | {:error, refusal}
  def create_variable(%Scope{} = scope, holder, attrs) do
    write(scope, fn scope, workspace ->
      with {:ok, target} <- target(scope, holder),
           :ok <- Access.check(scope, :"variable.edit", target || workspace) do
        changeset =
          %Variable{
            organisation_id: workspace.organisation_id,
            workspace_id: workspace.id,
            target_id: target && target.id,
            created_by_id: scope.user.id,
            updated_by_id: scope.user.id
          }
          |> Variable.changeset(attrs)
          |> lock_is_the_workspaces(target, attrs)

        with {:ok, changeset} <- check(scope, workspace, changeset),
             {:ok, variable} <- Repo.insert(changeset),
             :ok <- within_limits(scope, workspace, variable, changeset),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"variable.edit", variable, %{
                 after: %{name: variable.name, locked: variable.locked},
                 details: details(variable, "created")
               }) do
          {:ok, variable}
        end
      end
    end)
  end

  @doc """
  update_variable/3 changes a variable's name or value (`variable.edit`); the lock is
  `lock_variable/2`'s and `unlock_variable/2`'s. `{:ok, variable}`, or `{:error, refusal}`.
  A change that changes nothing leaves no entry.
  """
  @spec update_variable(Scope.t(), Variable.t(), map) :: {:ok, Variable.t()} | {:error, refusal}
  def update_variable(%Scope{} = scope, %Variable{} = variable, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    change(scope, variable, Map.take(attrs, ["name", "value"]), "updated")
  end

  @doc "lock_variable/2 locks a workspace's variable against the targets (`variable.edit`)."
  @spec lock_variable(Scope.t(), Variable.t()) :: {:ok, Variable.t()} | {:error, refusal}
  def lock_variable(%Scope{} = scope, %Variable{} = variable),
    do: change(scope, variable, %{"locked" => true}, "locked")

  @doc "unlock_variable/2 unlocks a workspace's variable (`variable.edit`)."
  @spec unlock_variable(Scope.t(), Variable.t()) :: {:ok, Variable.t()} | {:error, refusal}
  def unlock_variable(%Scope{} = scope, %Variable{} = variable),
    do: change(scope, variable, %{"locked" => false}, "unlocked")

  defp change(scope, %Variable{id: id}, attrs, change) do
    write(scope, fn scope, workspace ->
      with {:ok, current} <- lock_row(scope, id),
           :ok <- Access.check(scope, :"variable.edit", current) do
        changeset =
          current
          |> Variable.changeset(attrs)
          |> lock_is_the_workspaces(current, attrs)
          |> Ecto.Changeset.put_change(:updated_by_id, scope.user.id)

        case Audit.changed(current, Ecto.Changeset.apply_changes(changeset), [
               :name,
               :value,
               :locked
             ]) do
          nil ->
            if changeset.valid?, do: {:ok, current}, else: {:error, changeset}

          changed ->
            with {:ok, changeset} <- check(scope, workspace, changeset),
                 {:ok, updated} <- Repo.update(changeset),
                 :ok <- within_limits(scope, workspace, updated, changeset),
                 {:ok, _entry} <-
                   Audit.record(Repo, scope, :"variable.edit", updated, %{
                     before: Map.take(changed.before, [:name, :locked]),
                     after: Map.take(changed.after, [:name, :locked]),
                     details:
                       updated
                       |> details(change)
                       |> Map.put(:value_changed, Map.has_key?(changed.after, :value))
                   }) do
              {:ok, updated}
            end
        end
      end
    end)
  end

  # A repository's variable is never locked: the changeset casts no lock for it, and a lock
  # asked of one, new (its target given) or existing, is refused on `locked`, never
  # dropped without a word.
  defp lock_is_the_workspaces(changeset, holder, attrs) do
    if repository?(holder) and lock_asked?(attrs), do: refuse_lock(changeset), else: changeset
  end

  defp repository?(%Target{}), do: true
  defp repository?(%Variable{target_id: target_id}), do: not is_nil(target_id)
  defp repository?(_workspace), do: false

  defp lock_asked?(attrs) do
    Enum.any?(attrs, fn {key, value} -> to_string(key) == "locked" and value in [true, "true"] end)
  end

  defp refuse_lock(changeset) do
    Ecto.Changeset.add_error(
      changeset,
      :locked,
      dgettext_noop(
        "errors",
        "lock only a workspace's variable: a locked workspace variable replaces the same variable on every target"
      )
    )
  end

  @doc """
  delete_variable/2 removes a variable (`variable.edit`): `{:ok, variable}`, as it was,
  or `{:error, refusal}`.

  A deletion is checked against the limits, 126 names and 64 KiB, for every holder the
  variable reaches: the workspace and its repositories for a workspace's, the one
  repository for a repository's. It is let through when it leaves every holder no
  larger than before, in names and in bytes, and refused only when it makes a holder
  larger and leaves it over a limit: a changeset, the reason on `name` or on `value`, as
  an update's is. So a holder already over the limits can be brought back under them by
  deletions that shrink it and grow no other holder past them. Every other write is
  checked where it leaves the holders, whatever they were before.

  A deletion can make a holder larger: a repository's value that overrode the
  workspace's, or the workspace's that overrode the level above's, gives back the larger
  value it hid, to the repository or to the workspace and every repository that takes
  it; and a workspace's locked variable takes its lock with it, so the repositories'
  values it set aside are in force again, as after `unlock_variable/2`.
  """
  @spec delete_variable(Scope.t(), Variable.t()) :: {:ok, Variable.t()} | {:error, refusal}
  def delete_variable(%Scope{} = scope, %Variable{id: id}) do
    write(scope, fn scope, workspace ->
      with {:ok, current} <- lock_row(scope, id),
           :ok <- Access.check(scope, :"variable.edit", current),
           above = above_variables(workspace),
           before = holder_sizes(scope, above, current.target_id),
           {:ok, deleted} <- Repo.delete(current),
           :ok <- no_holder_grown_over(scope, above, before, current),
           {:ok, _entry} <-
             Audit.record(Repo, scope, :"variable.edit", deleted, %{
               before: %{name: deleted.name, locked: deleted.locked},
               details: details(deleted, "deleted")
             }) do
        {:ok, deleted}
      end
    end)
  end

  defp details(%Variable{} = variable, change) do
    %{
      change: change,
      name: variable.name,
      level: if(variable.target_id, do: "target", else: "workspace")
    }
    |> then(fn details ->
      if variable.target_id, do: Map.put(details, :target_id, variable.target_id), else: details
    end)
  end

  ## The level above

  @doc """
  check_above/2 checks a change of the variables of the level above the workspace
  (`Apiary.Policy.Above`, its `variables`), which the edition keeps and writes, against
  `workspaces`, as a save here is checked against the levels below it. `above` is the
  level's whole set as the change would leave it, each with its `name`, `value` and
  `locked` (`Apiary.Variables.Variable` structs, saved or not), not what changes.

  For each workspace, in the list's order, and each of its repositories:

    * `{:error, {:spelled_otherwise, workspace, name}}`: the workspace or one of its
      repositories sets a name of `above` spelled otherwise, compared without case;
      `name` is its spelling there;
    * `{:error, {:too_many_names, workspace}}` or `{:error, {:too_large, workspace}}`: the
      workspace, or one of its repositories, which is reported with its workspace, would
      be given more than 126 names or 64 KiB of names and values, counted as
      `Apiary.Variables.Resolution` resolves the chain: a name `above` locks counts its
      value, and the values below it set aside count nothing.

  `:ok` otherwise, and for no workspace. A lock of `above` on a name a workspace or a
  repository sets is no error: their values are set aside, as under a workspace's lock.
  What a variable must be by itself is not checked here: a name's rule
  (`Apiary.Variables.Variable.name_format/0`), a value's size
  (`Apiary.Variables.Variable.value_max/0`) and Forager's names
  (`Apiary.Variables.Denied`) are the edition's to check of each.

  It only reads, and takes no lock: the caller holds the rows, in one transaction, in
  the lock order (docs/access.md), as a write of a workspace's variables does. In order:
  the transaction; `Apiary.Policy.lock_workspaces/2` on every workspace the level
  reaches, which are `workspaces`; `Apiary.Access.reload/2` with `lock: :share`; the
  level's row `FOR UPDATE`; this check; then the write and its audit entry. A write
  of a workspace's variables locks the same workspace's row, so the two take turns, and
  each checks what the other wrote.
  """
  @spec check_above([%Workspace{}], [%Variable{}]) ::
          :ok
          | {:error, {:spelled_otherwise, %Workspace{}, name :: String.t()}}
          | {:error, {:too_many_names | :too_large, %Workspace{}}}
  def check_above(workspaces, above) when is_list(workspaces) and is_list(above) do
    names = for %{name: name} when is_binary(name) <- above, uniq: true, do: name

    Enum.reduce_while(workspaces, :ok, fn %Workspace{} = workspace, :ok ->
      case check_below(workspace, above, names) do
        :ok -> {:cont, :ok}
        {:error, _reason} = refusal -> {:halt, refusal}
      end
    end)
  end

  # One workspace under `above`: the spellings first, as a save checks them before the
  # limits, then the workspace's and its repositories' sizes.
  defp check_below(workspace, above, names) do
    if other = spelled_below(variables(workspace), names) do
      {:error, {:spelled_otherwise, workspace, other}}
    else
      case holders_within_limits(workspace, above, nil) do
        :ok -> :ok
        {:error, reason} -> {:error, {reason, workspace}}
      end
    end
  end

  ## The checks

  # What the changeset alone cannot see: Forager's names, the other levels' names and
  # locks, compared without case. Run only on a valid changeset.
  defp check(_scope, _workspace, %Ecto.Changeset{valid?: false} = changeset),
    do: {:error, changeset}

  defp check(scope, workspace, changeset) do
    name = Ecto.Changeset.get_field(changeset, :name)
    target_id = Ecto.Changeset.get_field(changeset, :target_id)
    id = Ecto.Changeset.get_field(changeset, :id)
    above = above_variables(workspace)

    cond do
      Denied.refused?(name) ->
        refuse(
          changeset,
          :name,
          dgettext_noop("errors", "names beginning QORY_ are reserved for Forager")
        )

      reason = Agent.refusal(name) ->
        agent_refusal(changeset, reason)

      locked_above?(above, scope, target_id, name) ->
        refuse(
          changeset,
          :name,
          dgettext_noop("errors", "is locked above, so it cannot be set here")
        )

      other = spelled_otherwise(above, scope, target_id, id, name) ->
        spelling_refusal(changeset, other)

      true ->
        {:ok, changeset}
    end
  end

  # Where the other spelling is: the level above, which the edition keeps over the
  # organisation's workspaces (`c:Apiary.Edition.above_workspace/1`), is named as the
  # organisation; the workspace's own variables and its repositories' are in this
  # workspace.
  defp spelling_refusal(changeset, {:above, other}) do
    refuse(
      changeset,
      :name,
      dgettext_noop("errors", "is %{name} in this organisation: use the same spelling"),
      name: other
    )
  end

  defp spelling_refusal(changeset, {:workspace, other}) do
    refuse(
      changeset,
      :name,
      dgettext_noop("errors", "is %{name} elsewhere in this workspace: use the same spelling"),
      name: other
    )
  end

  # A name with the prefix `AGENT_` that the agent could not read (`Apiary.Variables.Agent`).
  defp agent_refusal(changeset, :no_name),
    do: refuse(changeset, :name, dgettext_noop("errors", "needs a name after AGENT_"))

  defp agent_refusal(changeset, :not_a_name),
    do:
      refuse(
        changeset,
        :name,
        dgettext_noop("errors", "must continue after AGENT_ with a letter or _")
      )

  defp agent_refusal(changeset, :reserved),
    do:
      refuse(
        changeset,
        :name,
        dgettext_noop("errors", "names beginning AGENT_QORY_ are reserved for Qory")
      )

  defp refuse(changeset, field, message, keys \\ []),
    do: {:error, Ecto.Changeset.add_error(changeset, field, message, keys)}

  defp above_variables(workspace) do
    case Above.for_workspace(workspace) do
      %Above{variables: variables} when is_list(variables) -> variables
      _none -> []
    end
  end

  # A name the level above locks, or, for a repository's, one the workspace locks.
  defp locked_above?(above, scope, target_id, name) do
    key = String.downcase(name)

    Enum.any?(above, &(&1.locked == true and String.downcase(&1.name) == key)) or
      (not is_nil(target_id) and
         Repo.exists?(
           from v in variables(scope),
             where: is_nil(v.target_id) and v.locked and fragment("lower(?)", v.name) == ^key
         ))
  end

  # The other spelling of `name` set in a chain the variable is in, with where it is, or
  # nil: `{:above, other}` at the level above; `{:workspace, other}` in the workspace or
  # any of its repositories for a workspace's variable, or in the workspace for a
  # repository's. The variable's own row is left out, so a variable may change the case
  # of its own name.
  defp spelled_otherwise(above, scope, target_id, id, name) do
    key = String.downcase(name)

    case Enum.find(above, &(String.downcase(&1.name) == key and &1.name != name)) do
      %{name: other} ->
        {:above, other}

      nil ->
        query = variables(scope)
        query = if id, do: where(query, [v], v.id != ^id), else: query

        query =
          if target_id,
            do: where(query, [v], is_nil(v.target_id)),
            else: query

        if other = spelled_below(query, [name]), do: {:workspace, other}
    end
  end

  # The first variable of `query` that sets one of `names` spelled otherwise, compared
  # without case, by its own spelling, or nil: one query however many names.
  defp spelled_below(_query, []), do: nil

  defp spelled_below(query, names) do
    keys = Enum.map(names, &String.downcase/1)

    Repo.one(
      from v in query,
        join:
          n in fragment(
            "SELECT * FROM unnest(?::text[], ?::text[]) AS n(key, name)",
            ^keys,
            ^names
          ),
        on: field(n, :key) == fragment("lower(?)", v.name) and field(n, :name) != v.name,
        order_by: [asc: fragment("lower(?)", v.name), asc: v.name],
        select: v.name,
        limit: 1
    )
  end

  # After the write, in its transaction: every holder the variable reaches is within the
  # limits, or the write rolls back. A workspace's variable reaches the workspace and every
  # repository with variables of its own; a repository's, that repository.
  defp within_limits(scope, workspace, %Variable{target_id: target_id}, changeset) do
    scope
    |> holders_within_limits(above_variables(workspace), target_id)
    |> limits_refusal(changeset)
  end

  # After a deletion, in its transaction: `before` is `holder_sizes/3` as it was. A
  # deletion is refused only for a holder it makes larger, in names or in bytes, and
  # leaves over a limit, so deletions that shrink a holder already over the limits, and
  # grow no other past them, are how it is brought back under them.
  defp no_holder_grown_over(scope, above, before, %Variable{target_id: target_id} = variable) do
    before = Map.new(before)
    nothing = %{names: 0, bytes: 0}

    scope
    |> holder_sizes(above, target_id)
    |> Enum.filter(fn {holder, size} -> grew?(Map.get(before, holder, nothing), size) end)
    |> first_over()
    |> limits_refusal(Ecto.Changeset.change(variable))
  end

  defp grew?(before, size), do: size.names > before.names or size.bytes > before.bytes

  defp limits_refusal(:ok, _changeset), do: :ok

  # The limit is bound as `limit`, not `count`: a `count` makes the form's translation look
  # the message up as a plural (`ApiaryWeb.CoreComponents.translate_error/1`), and this
  # one's entry is singular.
  defp limits_refusal({:error, :too_many_names}, changeset) do
    refuse(
      changeset,
      :name,
      dgettext_noop(
        "errors",
        "Remove variables at any level until each target has at most %{limit}. A run takes at most %{limit} variables, and this change would raise a target's variables above %{limit}."
      ),
      limit: Resolution.max_names()
    )
  end

  defp limits_refusal({:error, :too_large}, changeset) do
    refuse(
      changeset,
      :value,
      dgettext_noop("errors", "would raise a target's variables above 64 KiB")
    )
  end

  # Whether every holder under `above`, the level above's variables, is within the
  # limits (`holder_sizes/3`): `:ok`, or the first holder's reason.
  defp holders_within_limits(source, above, target_id),
    do: source |> holder_sizes(above, target_id) |> first_over()

  defp first_over(sizes) do
    Enum.find_value(sizes, :ok, fn {_holder, size} ->
      case Resolution.check_size(size) do
        :ok -> nil
        {:error, _reason} = over -> over
      end
    end)
  end

  # The size of every holder under `above` that a variable at `target_id` reaches, each
  # `{holder, size}`: the workspace (`:workspace`) and each repository with variables of
  # its own when `target_id` is nil, else the one repository it names, whose size is the
  # workspace's when it has none of its own.
  #
  # The workspace's chain is resolved once; each repository's size is that one's plus
  # what its own variables add, from one grouped query over their names and value sizes
  # (no value is read), so it is two queries however many repositories there are.
  defp holder_sizes(source, above, target_id) do
    base = Resolution.resolve(levels(source, above, :workspace))
    base_size = Resolution.size(base)

    sizes =
      for {id, added, delta} <- repository_growth(source, base, target_id),
          do: {id, %{names: base_size.names + added, bytes: base_size.bytes + delta}}

    cond do
      is_nil(target_id) -> [{:workspace, base_size} | sizes]
      sizes == [] -> [{target_id, base_size}]
      true -> sizes
    end
  end

  # For each repository with variables of its own (or the one `target_id` names), what
  # they add to the workspace's resolution `base`: `{target_id, names, bytes}`. A name the
  # workspace's chain does not set adds itself and its value; one it sets replaces the
  # value's bytes; one it locks adds nothing. Names are ASCII, so another spelling of a
  # name is as long as it.
  defp repository_growth(source, %Resolution{entries: entries}, target_id) do
    keys = Enum.map(entries, &String.downcase(&1.name))
    sizes = Enum.map(entries, &byte_size(&1.value))
    locked = Enum.map(entries, &(not is_nil(&1.locked_by)))

    query =
      from v in variables(source),
        left_join:
          b in fragment(
            "SELECT * FROM unnest(?::text[], ?::int[], ?::boolean[]) AS b(key, size, locked)",
            ^keys,
            ^sizes,
            ^locked
          ),
        on: field(b, :key) == fragment("lower(?)", v.name),
        where: not is_nil(v.target_id),
        group_by: v.target_id,
        select:
          {v.target_id, filter(count(v.id), is_nil(field(b, :key))),
           coalesce(
             sum(
               fragment(
                 "CASE WHEN ? IS NULL THEN octet_length(?) + octet_length(?) WHEN ? THEN 0 ELSE octet_length(?) - ? END",
                 field(b, :key),
                 v.name,
                 v.value,
                 field(b, :locked),
                 v.value,
                 field(b, :size)
               )
             ),
             0
           )}

    query = if target_id, do: where(query, [v], v.target_id == ^target_id), else: query

    for {id, added, delta} <- Repo.all(query), do: {id, added, to_integer(delta)}
  end

  defp to_integer(%Decimal{} = decimal), do: Decimal.to_integer(decimal)
  defp to_integer(integer) when is_integer(integer), do: integer

  ## The write

  # A write to the scope's workspace's variables: in one transaction, the organisation
  # `FOR SHARE`, the workspace `FOR NO KEY UPDATE`, the membership read again under its
  # lock (the security policy's lock order, docs/access.md), then `fun`, which asks first.
  defp write(%Scope{workspace: %Workspace{id: workspace_id}} = scope, fun) do
    Repo.transact(fn ->
      :ok = Access.lock_places(scope)

      case Repo.one(
             from w in Workspace,
               where: w.id == ^workspace_id and w.organisation_id == ^scope.organisation.id,
               lock: "FOR NO KEY UPDATE"
           ) do
        %Workspace{} = workspace -> fun.(Access.reload(scope, lock: :share), workspace)
        nil -> {:error, :not_found}
      end
    end)
  end

  defp write(_scope, _fun), do: {:error, :not_found}

  defp lock_row(scope, id) do
    case Repo.one(from v in variables(scope), where: v.id == ^id, lock: "FOR UPDATE") do
      %Variable{} = variable -> {:ok, variable}
      nil -> {:error, :not_found}
    end
  end

  # The holder's target, read in the scope's workspace: nil for the workspace.
  defp target(_scope, holder) when holder in [:workspace, nil], do: {:ok, nil}

  defp target(%Scope{workspace: %Workspace{id: workspace_id}} = scope, %Target{id: id}) do
    case Repo.one(
           from t in Target,
             where:
               t.id == ^id and t.workspace_id == ^workspace_id and
                 t.organisation_id == ^scope.organisation.id
         ) do
      %Target{} = target -> {:ok, target}
      nil -> {:error, :not_found}
    end
  end
end

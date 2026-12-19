defmodule Apiary.VariablesApi do
  @moduledoc """
  The variables and secrets in force at one place of the instance, an organisation, a
  workspace or a target: the answer to `GET /v1/variables?scope=<scope>`, signed with a
  diagnostics key (`ApiaryWeb.Contract.VariablesController`), in the shape of the
  diagnostics contract's variable list
  (`priv/contract/diagnostics/v1/variables.schema.json`, with its refusal,
  `variables-refusal.schema.json`, vendored from the integrations at the commit in
  `test/fixtures/contract/diagnostics/v1/.contract-ref`). Its caller has asked
  `Apiary.Access` (`variable.list_instance`), and the key reads every place of the
  instance.

  **The query.** One parameter, `scope`, given once: `<organisation slug>` for an
  organisation, `<organisation slug>/<workspace slug>` for a workspace, and
  `<organisation slug>/<workspace slug>/<target id>` for a target, its `tg_` id
  (`Apiary.Runs.Target`), everything after the second slash. A slug is 1 to 40 lower-case
  letters, digits and hyphens, with no hyphen at either end. The query is read as the run
  list reads its query (`Apiary.Runs.RunList.parse/1`, `Apiary.Contract.Query`): the raw
  query string, each `+` a space, then percent-decoded; a name that is not `scope`,
  `scope` given twice or empty, or a value outside its rule, is refused with the
  parameter's name, and so is a query without `scope`.

  **The list.** For each name in force at the place, compared without case, the level
  that set its value in force (`scope`: `organisation`, `workspace` or `target`), whether
  that level locks it against the levels below (`locked`), whether it is a secret, and,
  for a variable alone, its value. A secret's value is never read: its names come from
  queries that select no value. The resolution is the core's
  (`Apiary.Variables.Resolution`), as a run of the place would have it: for a workspace or
  a target, `Apiary.Variables.resolve_as_instance/2`; for an organisation, its secrets'
  names where the edition seals them (`c:Apiary.Edition.organisation_secrets/2`, `:seal`,
  as `Apiary.Secrets.chain_names/2` reads them), then its variables
  (`c:Apiary.Edition.organisation_variables/2`, `:list`). An entry that no level sets in
  force, an `AGENT_` name a lock above sets aside, is left out. The entries are ordered by
  name, compared without case.

  The list writes nothing, records no read, and logs none of the query's slugs and ids.

  **A person's set and unset.** `member_scope/3`, `set/4` and `unset/3` answer a signed
  `POST /v1/variables/<name>?scope=<scope>` and `POST /v1/variables/<name>/unset?scope=<scope>`
  of a member key (`ApiaryWeb.Contract.MemberVariablesController`). They act as the key's
  person, never as the key: the scope is the person's, rebuilt for each request
  (`Apiary.Organisations.resolve_scope/4`), so the person must reach the place, the
  writes ask `Apiary.Access` as the pages do, and the audit trail and `updated_by_id` name
  the person. The writes are the pages' (`Apiary.Variables`, `Apiary.Secrets`, and, for an
  organisation, `c:Apiary.Edition.organisation_variables/2`), which read the membership
  again under their locks and let go the runs that wait for a name they set.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Edition, Organisations, PublicId, Repo, Secrets, Variables}
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Contract.Query
  alias Apiary.Connections.Connection
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.Target
  alias Apiary.Secrets.Secret
  alias Apiary.Variables.Resolution

  @slug Regex.compile!("\\A#{Query.slug()}\\z")

  @typedoc "A place named by `scope`, before the database is read."
  @type place :: %{
          organisation: String.t(),
          workspace: String.t() | nil,
          target: String.t() | nil
        }

  @doc """
  parse_scope/1 is the place that `query`, the raw query string, names in `scope`:
  `{:ok, place}`, or `{:error, parameter}` with the name of the first parameter that
  breaks its rule, as the refusal shows it, `"scope"` for a query without it. It reads no
  database.
  """
  @spec parse_scope(String.t()) :: {:ok, place} | {:error, String.t()}
  def parse_scope(query) when is_binary(query) do
    query
    |> String.split("&")
    # An empty pair, as of `a=1&&b=2` or a trailing `&`, is no parameter, as Plug reads it.
    |> Enum.reject(&(&1 == ""))
    |> Enum.reduce_while(nil, fn pair, found ->
      {name, value} = Query.pair(pair)

      with "scope" <- name,
           nil <- found,
           {:ok, place} <- place(value) do
        {:cont, place}
      else
        _refused -> {:halt, {:error, Query.shown(name)}}
      end
    end)
    |> case do
      nil -> {:error, "scope"}
      {:error, _parameter} = refused -> refused
      place -> {:ok, place}
    end
  end

  defp place(value) do
    case String.split(value, "/", parts: 3) do
      [organisation] ->
        if slug?(organisation), do: {:ok, place(organisation, nil, nil)}, else: :error

      [organisation, workspace] ->
        if slug?(organisation) and slug?(workspace),
          do: {:ok, place(organisation, workspace, nil)},
          else: :error

      [organisation, workspace, target] ->
        if slug?(organisation) and slug?(workspace) and PublicId.valid?("tg", target),
          do: {:ok, place(organisation, workspace, target)},
          else: :error
    end
  end

  defp place(organisation, workspace, target),
    do: %{organisation: organisation, workspace: workspace, target: target}

  defp slug?(slug), do: Regex.match?(@slug, slug)

  @doc """
  list/1 is the list of the variables and secrets at `place`, as the contract's document:
  `{:ok, %{"variables" => entries}}`, or `{:error, :not_found}` for an organisation, a
  workspace or a target of it that does not exist.
  """
  @spec list(place) :: {:ok, map} | {:error, :not_found}
  def list(%{organisation: organisation} = place) do
    with %Organisation{} = organisation <-
           Repo.one(from(o in Organisation, where: o.slug == ^organisation), log: false),
         {:ok, resolution} <- resolution(organisation, place) do
      {:ok, %{"variables" => resolution.entries |> Enum.flat_map(&entry/1)}}
    else
      _none -> {:error, :not_found}
    end
  end

  defp resolution(organisation, %{workspace: nil}) do
    variables = Edition.organisation_variables(organisation, :list)
    {:ok, Resolution.resolve([{:above, secret_names(organisation.id) ++ variables}])}
  end

  defp resolution(organisation, %{workspace: slug, target: target}) do
    with %Workspace{} = workspace <-
           Repo.one(
             from(w in Workspace,
               where: w.organisation_id == ^organisation.id and w.slug == ^slug
             ),
             log: false
           ),
         {:ok, holder} <- holder(workspace, target) do
      {:ok, Variables.resolve_as_instance(workspace, holder)}
    end
  end

  defp holder(_workspace, nil), do: {:ok, :workspace}

  defp holder(workspace, public_id) do
    case Repo.one(
           from(t in Target,
             where:
               t.public_id == ^public_id and t.workspace_id == ^workspace.id and
                 t.organisation_id == ^workspace.organisation_id
           ),
           log: false
         ) do
      %Target{} = target -> {:ok, target}
      nil -> :error
    end
  end

  # The names of the organisation's stored secrets, as `Apiary.Secrets.chain_names/2` reads
  # them for its level: only where the edition seals them, never a model provider's keys,
  # and no value.
  defp secret_names(organisation_id) do
    if Edition.organisation_secrets(nil, :seal) == :ok do
      Repo.all(
        from(s in Secret,
          where: s.organisation_id == ^organisation_id and is_nil(s.workspace_id),
          where:
            s.id not in subquery(
              from(c in Connection,
                where: c.organisation_id == ^organisation_id and not is_nil(c.secret_id),
                select: c.secret_id
              )
            ),
          order_by: [asc: fragment("lower(?)", s.name), asc: s.id],
          select: %{name: s.name, locked: s.locked, secret: true}
        ),
        log: false
      )
    else
      []
    end
  end

  @levels %{above: "organisation", workspace: "workspace", target: "target"}

  # An entry of the document; none for a name no level sets in force.
  defp entry(%{set_by: nil}), do: []

  defp entry(%{name: name, kind: kind, set_by: set_by, locked_by: locked_by} = resolved) do
    entry = %{
      "name" => name,
      "scope" => Map.fetch!(@levels, set_by),
      "secret" => kind == :secret,
      "locked" => not is_nil(locked_by)
    }

    case kind do
      :variable -> [Map.put(entry, "value", resolved.value)]
      :secret -> [entry]
    end
  end

  ## A person's set and unset

  @typedoc "The level a write is at: the organisation, the workspace, or one of its targets."
  @type level :: :organisation | :workspace | Target.t()

  @typedoc "What a set writes: a secret or a variable, and its value."
  @type change :: %{secret: boolean, value: String.t()}

  @typedoc """
  Why a write is refused: the reasons of `Apiary.Access`, a changeset with the reason on
  `name` or `value`, `:several_values` for a secret with several values, which a set does
  not change, or a refusal of `Apiary.Secrets` (`{:in_use, uses}`,
  `:key_unavailable`).
  """
  @type refusal :: Apiary.Access.reason() | Ecto.Changeset.t() | :several_values | term

  @doc """
  member_scope/3 is the scope `person` acts in at `place`, with `origin`, and the level of
  `place`: `{:ok, scope, level}`, or `{:error, :not_found}` for a place that does not exist
  or that the person does not reach. The scope is the person's alone: no access key is in
  it.
  """
  @spec member_scope(%User{}, place, Scope.origin()) ::
          {:ok, Scope.t(), level} | {:error, :not_found}
  def member_scope(%User{} = person, %{organisation: organisation} = place, origin) do
    with {:ok, scope} <-
           Organisations.resolve_scope(Scope.for_user(person), organisation, place.workspace),
         {:ok, level} <- level(scope, place) do
      {:ok, Scope.put_origin(scope, origin), level}
    else
      _unreached -> {:error, :not_found}
    end
  end

  defp level(_scope, %{workspace: nil}), do: {:ok, :organisation}
  defp level(scope, %{target: target}), do: holder(scope.workspace, target)

  @doc """
  set/4 sets `name` at `level` as `change` says, a variable or a secret: a new value for
  the one of that kind the level sets, compared without case, its name and its lock kept,
  or else a new one of that name, unlocked, a secret with one value and no hosts. A
  secret with one value keeps its value id; a secret with several values is refused,
  `:several_values`. A name the level sets as the other kind is refused by the save, on
  `name`. `:ok`, or `{:error, refusal}`.
  """
  @spec set(Scope.t(), level, String.t(), change) :: :ok | {:error, refusal}
  def set(%Scope{} = scope, level, name, %{secret: secret?, value: value})
      when is_binary(name) and is_boolean(secret?) and is_binary(value) do
    scope |> set_at(level, name, secret?, value) |> written()
  end

  defp set_at(scope, :organisation, name, false, value),
    do: Edition.organisation_variables(scope, {:set, name, value})

  defp set_at(scope, :organisation, name, true, value) do
    with {:ok, secrets} <- Secrets.list_organisation_secrets(scope) do
      case named(secrets, name) do
        nil -> Secrets.create_organisation_secret(scope, %{name: name, value: value})
        secret -> set_value(scope, secret, value)
      end
    end
  end

  defp set_at(scope, holder, name, false, value) do
    with {:ok, variables} <- Variables.list_variables(scope, holder) do
      case named(variables, name) do
        nil -> Variables.create_variable(scope, holder, %{name: name, value: value})
        variable -> Variables.update_variable(scope, variable, %{value: value})
      end
    end
  end

  defp set_at(scope, holder, name, true, value) do
    with {:ok, secrets} <- Secrets.list_secrets(scope, holder) do
      case named(secrets, name) do
        nil -> Secrets.create_secret(scope, %{name: name, value: value}, holder)
        secret -> set_value(scope, secret, value)
      end
    end
  end

  # A secret's one value, its value id, if it has one, kept; a secret of several values is
  # set on its page.
  defp set_value(scope, %Secret{values: [%{value_id: value_id}]} = secret, value),
    do: Secrets.set_value(scope, secret, value_id, value)

  defp set_value(_scope, %Secret{}, _value), do: {:error, :several_values}

  @doc """
  unset/3 removes the variable or the secret that `level` sets as `name`, compared without
  case: `:ok`, or `{:error, refusal}`, `:not_found` for a name the level does not set,
  which a name it inherits is not.
  """
  @spec unset(Scope.t(), level, String.t()) :: :ok | {:error, refusal}
  def unset(%Scope{} = scope, level, name) when is_binary(name),
    do: scope |> unset_at(level, name) |> written()

  defp unset_at(scope, :organisation, name) do
    # Where the organisation's secrets are not shown, it has none of the name.
    secrets =
      case Secrets.list_organisation_secrets(scope) do
        {:ok, secrets} -> {:ok, secrets}
        {:error, :not_found} -> {:ok, []}
        {:error, _reason} = refused -> refused
      end

    with {:ok, secrets} <- secrets do
      case named(secrets, name) do
        nil -> Edition.organisation_variables(scope, {:unset, name})
        secret -> Secrets.delete_secret(scope, secret)
      end
    end
  end

  defp unset_at(scope, holder, name) do
    with {:ok, variables} <- Variables.list_variables(scope, holder),
         {:ok, secrets} <- Secrets.list_secrets(scope, holder) do
      case {named(variables, name), named(secrets, name)} do
        {nil, nil} -> {:error, :not_found}
        {nil, secret} -> Secrets.delete_secret(scope, secret)
        {variable, _none} -> Variables.delete_variable(scope, variable)
      end
    end
  end

  defp named(rows, name) do
    name = String.downcase(name)
    Enum.find(rows, &(String.downcase(&1.name) == name))
  end

  defp written({:ok, _written}), do: :ok
  defp written({:error, _refusal} = refused), do: refused
end

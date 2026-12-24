defmodule Apiary.ModelChoices do
  # The model choices of an organisation: which runtime, model provider, key, model, effort
  # and tier map its runs use (`Apiary.ModelChoices.ModelChoice`), set at levels 2 to 6 here and
  # resolved for each run by `Apiary.ModelChoices.Resolution`.
  #
  # ## Places
  #
  # A choice is set at a place, given to the functions here as a holder and a workflow:
  #
  #   * `:organisation`, the organisation's default (level 6), with no workflow;
  #   * `:workspace`, the scope's workspace (level 5), or `{:workspace, workflow}` (level 4);
  #   * a target of the scope's workspace (`Apiary.Runs.Target`, level 3), or
  #     `{target, workflow}` (level 2).
  #
  # A workflow name is a lower-case letter, then up to 54 lower-case letters, digits and
  # hyphens. A place with a workflow of another form is not found. A run reads the
  # choices of its workflow, the same key as its time limit (`Apiary.TimeLimits`): with
  # the workflow model, its stage entry's (`Apiary.Stages.run_workflow/1`); without it,
  # the workflow of the one row with a workflow at its places, else the first workflow of
  # the current process version (`Apiary.Stacks.workflow/2`).
  #
  # ## Who
  #
  # Levels 2 to 5 are written under `model_choice.write`, asked of the workspace or the
  # target; level 6 under `provider.write`, asked of the organisation. Reading is
  # `connection.read`.
  # Every write leaves one entry in its transaction, about the choice, of the action it was
  # asked under: `details.change` is `choice_set`, `choice_changed`, `choice_locked`,
  # `choice_unlocked` or `choice_removed`, with the `level`, the `workflow`, the target's
  # `target_id`, and `name`, the place's name. Its `before` and `after` are the choice's
  # fields, its fallbacks among them, each with its provider's public id.
  #
  # A workflow's choice in a workspace (level 4) is deleted with no action asked when the
  # workspace no longer keeps the workflow (`Apiary.Processes.kept_workflows/1`): by the
  # change that leaves it unused, a save of the process, the close of a work item or the
  # end of a run (`delete_unkept/3`); or by the removal of its provider
  # (`delete_leftovers_using/2`). Its entry is `choice_removed`, as the scope of that
  # change, with `details.cause` `workflow_not_in_use`; such a delete takes the
  # workspace's row `FOR NO KEY UPDATE`, or the provider's row `FOR UPDATE`, then the
  # choice's row `FOR UPDATE`. With the feature `workflow_model` off, no choice is a leftover
  # (`Apiary.Processes`).
  #
  # Everything here needs the features `factory` and `secrets`, shown to the scope: with
  # either off, every function answers `{:error, :not_found}`.
  #
  # ## Refused on save
  #
  # A save is checked, each refusal a changeset error on its field:
  #
  #   * `runtime`: a runtime of the catalogue (`Apiary.Kinds.Runtimes`), or none for the
  #     default (`default_runtime/0`);
  #   * `provider`: needed at every level; a model provider of the chain the choice is set
  #     on (`is invalid` otherwise), that applies to the workspace, and that serves the
  #     choice's runtime (`Apiary.Kinds.Providers.serve/2`). A deny rule of the security
  #     policy is not asked: it never blocks a host of an integration;
  #   * `model` and `effort`: a model id of the form `@model_id` takes, any one. The
  #     effort is one of the model's offered effort values, and none for a model with
  #     none;
  #   * `tiers`: tiers among `Apiary.ModelChoices.Resolution.tiers/0`, each a model id, or
  #     a map of `model` and `effort`, or of `family` and `effort`: the newest model of
  #     that family, resolved at each run's claim. A tier with a blank model is left out,
  #     and so is a blank effort, as a form posts them. At levels 4, 5 and 6 every tier is
  #     needed, and the first missing one is refused. A model id or an effort of the
  #     wrong form is refused once for each tier that has one. Each tier's model is one
  #     of the provider's models as `Apiary.ModelChoices.Resolution.tier_ok?/2` reads
  #     them: of its description, or one its model list has or had
  #     (`Apiary.ModelChoices.ModelList`), any id where the description lists no model; a
  #     model of another provider is refused. A tier's family is one of the model list.
  #     Each tier's effort is checked as `effort` is. These checks go through the tiers
  #     in the order the Model page design shows them (`tiers/0` reversed, `thinking`
  #     first), and only the first refused tier's model or effort is refused. Each
  #     refusal of a tier has the bindings `tier`, its name as the Model page design
  #     names it (`tier_name/1`), and `field`, `:model` or `:effort`, the field it is
  #     about;
  #   * `fallbacks`: a list of the providers runs use, in order, while every key of the
  #     choice's provider is in cooldown, each a map of `provider`, `runtime` and
  #     `tiers`. A workflow's choice (levels 2 and 4) has none: runs use the fallbacks of
  #     the choice without the workflow. A save of levels 2 and 4 with fallbacks is
  #     refused, and one without `fallbacks` keeps none of the place's. Each fallback's
  #     runtime is needed and checked as `runtime` is; its provider is checked as
  #     `provider` is, against the fallback's runtime; and its tiers as `tiers` are at
  #     level 5, every tier needed, against that provider and runtime. The choice's
  #     provider, a provider of its key group (one of the same kind, chain and settings,
  #     `Apiary.ModelKeys.Group.same?/2`), and a provider of an earlier fallback's key
  #     group are refused, once the fallback's provider passes its check; a refusal of
  #     another provider of a key group has `chosen`, the name of the provider chosen
  #     already of that group. Each refusal is on `fallbacks`, with the fallback's index
  #     from 0 (`fallback`); a refusal of its tiers has the bindings of a refusal of
  #     `tiers` (`tier` and `field`), and any other its field (`field`, `:provider` or
  #     `:runtime`). At levels 3, 5 and 6, a save without `fallbacks` keeps the place's
  #     fallbacks, checked again as sent ones are, but with no error for those of the
  #     choice's key group and for all but the first of one other key group, which it
  #     drops, and the audit entry of the save has their providers' public ids as
  #     `dropped_fallbacks`; an empty list leaves none. Either way, a save that chooses a
  #     provider other than the place's drops a fallback of that provider's key group,
  #     with no error, and a save that sends fallbacks has those it drops as
  #     `dropped_fallbacks` too. No number bounds them: each is another provider of the
  #     organisation.
  #
  # A stored choice that these rules refuse (one without a provider, with fewer tiers at
  # levels 4 to 6, or with tiers of another provider) stays as it is until its place is
  # saved again; that save is refused until it fits. A stored choice of levels 2 and 4
  # with fallbacks loses them at its next save.
  #
  # A model's **offered effort values** are its effort values, the description's where it
  # lists the model, else the model list's (`Resolution.efforts/2`), that the runtime
  # (`Apiary.Kinds.Runtime`, `effort_values`) has too, in the runtime's order. A
  # resolution reads only these.
  #
  # The organisation's default has no workspace, so the workspace is not asked of it: a
  # run whose workspace the default's provider does not reach is ended at its claim. A
  # provider whose keys are a workspace's secret, which reaches that workspace alone, is
  # refused at the default, on `provider`.
  #
  # The runs of an organisation read the choices of the organisation's chain
  # ("organisation") alone. A read or a write given any other chain is
  # `{:error, :not_found}`.
  #
  # ## Locks
  #
  # A write of levels 2 to 5 takes the organisation's rows `FOR SHARE`
  # (`Apiary.Access.lock_places/1`), the workspace's row `FOR NO KEY UPDATE`, the membership
  # `FOR SHARE`, then the provider's row `FOR SHARE`, then the rows of the fallbacks'
  # providers `FOR SHARE`, then the choice's row `FOR UPDATE`.
  # A write of level 6 takes the organisation's rows and the membership, then the
  # organisation's integrations lock (`Apiary.Connections.lock/1`), then the provider's
  # row and the choice's row. A provider's change takes the provider's row `FOR UPDATE`, so
  # a save and a change of the same provider take turns, and each sees what the other
  # wrote.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Apiary.{Access, Audit, Connections, Features, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Connections.{Connection, ConnectionWorkspace}
  alias Apiary.Kinds.{Provider, Providers, Runtime, Runtimes}
  alias Apiary.ModelChoices.{Fallback, Listed, ModelChoice, ModelList, Resolution}
  alias Apiary.ModelKeys.Group
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.Target
  alias Apiary.Secrets.Value
  alias ApiaryWeb.Format

  # A workflow's name.
  @workflow ~r/\A[a-z][a-z0-9-]{0,54}\z/

  # How many places a refusal names before "and N more".
  @shown 5

  @model_id ~r/\A[A-Za-z0-9][!-~]{0,199}\z/
  @effort ~r/\A[a-z][a-z0-9-]{0,31}\z/

  @typedoc "Whose choice: the organisation's default, the scope's workspace, or a target of it."
  @type holder :: :organisation | :workspace | Target.t()

  @typedoc "A place of a choice: a holder, alone or with a workflow."
  @type place :: holder | {:workspace | Target.t(), String.t()}

  @typedoc """
  A place as a refusal names it: its `level`, the `workspace`'s name, the `target`'s name
  and the `workflow`'s name (Apiary.Stages.workflow_name/2).
  """
  @type named_place :: %{
          level: ModelChoice.level(),
          workspace: String.t() | nil,
          target: String.t() | nil,
          workflow: String.t() | nil
        }

  @doc false
  # default_runtime/0 is the runtime of a choice with none, and of a run whose choices
  # have no provider: the catalogue's only runtime (`Apiary.Kinds.Runtimes`).
  # With more than one in the catalogue, its first, in the catalogue's order.
  @spec default_runtime() :: Runtime.t()
  def default_runtime, do: hd(Runtimes.list())

  @doc false
  # runtime/1 is the runtime named `name`, the default for nil: `{:ok, runtime}`, or
  # `:error` for a name the catalogue does not have (any more).
  @spec runtime(String.t() | nil) :: {:ok, Runtime.t()} | :error
  def runtime(nil), do: {:ok, default_runtime()}
  def runtime(name), do: Runtimes.fetch(name)

  @doc false
  # tier_name/1 is the name the Model page design shows for `tier`, one of
  # `Resolution.tiers/0`, in sentence case and in the process's locale. A refusal that
  # names a tier uses it too.
  @spec tier_name(String.t()) :: String.t()
  def tier_name("thinking"), do: pgettext("model tier", "Thinking")
  def tier_name("balanced"), do: pgettext("model tier", "Balanced")
  def tier_name("light"), do: pgettext("model tier", "Light")

  ## Reading

  @doc false
  # list_choices/2 is the choices of the organisation's chain at the organisation's default
  # and, where the scope has a workspace, at the workspace and its targets, each with its
  # provider, its target, and its fallbacks in their order, each with its provider:
  # `{:ok, choices}` for a reader who may `connection.read`; else `{:error, reason}`. Given
  # any `chain` but "organisation", `{:error, :not_found}`.
  @spec list_choices(Scope.t(), String.t()) ::
          {:ok, [ModelChoice.t()]} | {:error, Access.reason()}
  def list_choices(%Scope{} = scope, chain \\ "organisation") do
    with :ok <- shown(scope),
         :ok <- chain_readable(chain),
         {:ok, organisation} <- may_read(scope) do
      query =
        from c in ModelChoice,
          where: c.organisation_id == ^organisation.id and c.chain == ^chain,
          order_by: [asc: c.workspace_id, asc: c.target_id, asc: c.workflow, asc: c.id],
          preload: [:connection, :target, fallbacks: :connection]

      query =
        case scope.workspace do
          %Workspace{id: id} -> where(query, [c], is_nil(c.workspace_id) or c.workspace_id == ^id)
          nil -> where(query, [c], is_nil(c.workspace_id))
        end

      {:ok, Repo.all(query)}
    end
  end

  @doc false
  # resolve/3 is what the choices come to for the runs of `workflow` at `holder`, the
  # scope's workspace or a target of it, as `Apiary.ModelChoices.Resolution.resolve/1`
  # answers: `{:ok, {:ok, resolution}}`, `{:ok, :none}` or
  # `{:ok, {:error, :provider_removed}}`, for a reader who may `connection.read`; else
  # `{:error, reason}`.
  @spec resolve(Scope.t(), :workspace | Target.t(), String.t()) ::
          {:ok, {:ok, Resolution.t()} | :none | {:error, :provider_removed}}
          | {:error, Access.reason()}
  def resolve(%Scope{workspace: %Workspace{} = workspace} = scope, holder, workflow) do
    with :ok <- shown(scope),
         {:ok, _organisation} <- may_read(scope),
         true <- workflow?(workflow),
         {:ok, target} <- target(scope, holder) do
      {:ok, Resolution.resolve(input(workspace, target, workflow))}
    else
      false -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def resolve(%Scope{}, _holder, _workflow), do: {:error, :not_found}

  # What a resolution reads for the runs of `workflow` of `workspace` at `target`, nil for
  # none: the choices of the organisation's chain that may reach them, each with its
  # fallbacks, and the providers those refer to. Read without a lock.
  defp input(%Workspace{} = workspace, target, workflow) do
    input = choices_for(workspace, target, workflow)
    input = %{input | choices: Repo.preload(input.choices, :fallbacks)}

    ids =
      for choice <- input.choices,
          id <- [choice.connection_id | Enum.map(choice.fallbacks, & &1.connection_id)],
          is_binary(id),
          uniq: true,
          do: id

    rows = provider_rows(workspace.organisation_id, input.choices, ids)

    input
    |> Map.put(:providers, resolution_providers(rows))
    |> Map.put(:rows, rows)
  end

  # The provider rows of the organisation's chain that `choices` and their fallbacks use,
  # or those of `ids`.
  defp provider_rows(organisation_id, choices, ids \\ nil) do
    ids =
      ids ||
        for choice <- choices,
            id <- [choice.connection_id | Enum.map(choice.fallbacks, & &1.connection_id)],
            is_binary(id),
            uniq: true,
            do: id

    if ids == [] do
      []
    else
      Repo.all(
        from c in Connection,
          where:
            c.id in ^ids and c.organisation_id == ^organisation_id and
              not is_nil(c.provider_kind) and c.chain == "organisation"
      )
    end
  end

  @doc false
  # shared_models/3 is the model choices of `workflows`, the workflows of a stage with
  # `shared_run: true` of `workspace`, at `target` (nil for none: the workspace's levels
  # 4 to 6), as `Apiary.Processes.shared_models/3` takes them: `choices`, each workflow's
  # resolution by its name (`Apiary.ModelChoices.Resolution.resolve/1`), and `providers`,
  # the `name`, the catalogue `description` (`Apiary.Connections.provider/1`), `group`,
  # its key group for the workspace (`Apiary.ModelKeys.Group.member_ids/4`, the row ids
  # sorted, the same for each provider of the group), and `keyed`, whether a provider of
  # that group has a model key, of each provider those choices and their fallbacks use,
  # by row id, and of `start_ids`, the providers a continuation starts on. Read without a
  # lock.
  @spec shared_models(Workspace.t(), Target.t() | nil, [String.t()], [Ecto.UUID.t()]) :: map
  def shared_models(%Workspace{} = workspace, target, workflows, start_ids \\ [])
      when is_list(workflows) and is_list(start_ids) do
    inputs = Map.new(workflows, &{&1, input(workspace, target, &1)})
    choices = Map.new(inputs, fn {workflow, input} -> {workflow, Resolution.resolve(input)} end)

    rows =
      Enum.flat_map(Map.values(inputs), &Map.get(&1, :rows, [])) ++
        provider_rows(workspace.organisation_id, [], start_ids)

    %{
      choices: choices,
      providers:
        rows |> described_providers() |> in_groups(workspace.organisation_id, workspace.id)
    }
  end

  # `providers`, as `described_providers/1` returns them, each with its key group for the
  # workspace `workspace_id` of the organisation `organisation_id` (nil for a workspace
  # not yet made) and whether a provider of that group has a key.
  defp in_groups(providers, organisation_id, workspace_id) do
    ids = Map.keys(providers)
    members = Group.member_ids(organisation_id, workspace_id, ids)
    keyed = Group.member_ids(organisation_id, workspace_id, ids, keyed: true)

    Map.new(providers, fn {id, provider} ->
      {id,
       Map.merge(provider, %{
         group: members |> Map.get(id, [id]) |> Enum.sort(),
         keyed: provider.keyed or length(Map.get(keyed, id, [id])) > 1
       })}
    end)
  end

  @doc false
  # default_models/1 is what `shared_models/3` returns for a workspace not yet made in the
  # organisation `organisation` (a scope or the organisation): only its default (level 6)
  # reaches it. The default choice, with its fallbacks and their providers, resolved once
  # (`Apiary.ModelChoices.Resolution.resolve/1`, which places a level-6 choice whatever
  # the workspace and the workflow), is `default`, the choice of every workflow. Each
  # provider has its key group of the providers for every workspace, the only ones that
  # reach a workspace not yet made. Read without a lock.
  @spec default_models(Scope.t() | Organisation.t()) :: map
  def default_models(%Scope{organisation: %Organisation{} = organisation}),
    do: default_models(organisation)

  def default_models(%Organisation{id: organisation_id}) do
    choices =
      Repo.all(
        from c in ModelChoice,
          where: c.organisation_id == ^organisation_id and c.chain == "organisation",
          where: is_nil(c.workspace_id),
          preload: :fallbacks
      )

    rows = provider_rows(organisation_id, choices)

    input = %{
      choices: choices,
      workspace_id: nil,
      target_id: nil,
      workflow: nil,
      providers: resolution_providers(rows),
      default_runtime: default_runtime().name,
      effort_values: Map.new(Runtimes.list(), &{&1.name, &1.effort_values})
    }

    %{
      choices: %{},
      default: Resolution.resolve(input),
      providers: rows |> described_providers() |> in_groups(organisation_id, nil)
    }
  end

  # Each provider's name, catalogue description and whether it has a model key
  # (`keyed`), by row id.
  defp described_providers(rows) do
    rows = Enum.uniq_by(rows, & &1.id)
    keyed = keyed_secrets(rows)

    Map.new(rows, fn row ->
      {row.id,
       %{
         name: row.name,
         description: Connections.provider(row),
         keyed: MapSet.member?(keyed, row.secret_id)
       }}
    end)
  end

  # The ids of the secrets of `rows` that have at least one value: a provider's keys are
  # the values of its secret.
  defp keyed_secrets(rows) do
    case rows |> Enum.map(& &1.secret_id) |> Enum.filter(&is_binary/1) do
      [] ->
        MapSet.new()

      ids ->
        from(v in Value, where: v.secret_id in ^ids, distinct: true, select: v.secret_id)
        |> Repo.all()
        |> MapSet.new()
    end
  end

  @doc false
  # choices_for/3 is what a resolution reads of the choices for the runs of `workflow` of
  # `workspace` at `target`, nil for none, without the providers: the choices of the
  # organisation's chain that may reach them, at all five levels, read without a lock, as
  # `Apiary.ModelChoices.Resolution.resolve/1` takes them. A `workflow` of nil, for a run
  # with none, reaches no choice of levels 2 and 4. `Apiary.Dispatches.RunSettings`
  # reads the providers itself, once it holds their rows.
  @spec choices_for(Workspace.t(), Target.t() | nil, String.t() | nil) :: map
  def choices_for(%Workspace{} = workspace, target, workflow) do
    target_id = target && target.id

    # The rows of the workspace, and of its target where the run has one.
    in_place =
      if target_id,
        do:
          dynamic(
            [c],
            c.workspace_id == ^workspace.id and
              (is_nil(c.target_id) or c.target_id == ^target_id)
          ),
        else: dynamic([c], c.workspace_id == ^workspace.id and is_nil(c.target_id))

    choices =
      Repo.all(
        from c in ModelChoice,
          where:
            ^dynamic(
              [c],
              c.organisation_id == ^workspace.organisation_id and c.chain == "organisation" and
                (is_nil(c.workspace_id) or ^in_place)
            )
      )

    %{
      choices: choices,
      workspace_id: workspace.id,
      target_id: target_id,
      workflow: workflow,
      default_runtime: default_runtime().name,
      effort_values: Map.new(Runtimes.list(), &{&1.name, &1.effort_values})
    }
  end

  @doc false
  # resolution_provider/3 is `provider`, a provider connection, as
  # `Apiary.ModelChoices.Resolution` reads a provider: its default model and its
  # description's models, each with the effort values its description lists, from
  # `described`, what `Connections.provider/1` returned for it, read once by the caller,
  # or nil to read it here; no models for a provider without a description. The
  # resolution keeps those its runtime offers too. `listed` and `families` are those of
  # `list`, the model list of the provider's kind, or nil to read it here.
  @spec resolution_provider(
          Connection.t(),
          {:ok, Provider.t()} | {:error, atom} | nil,
          ModelList.t() | nil
        ) :: Resolution.provider()
  def resolution_provider(%Connection{} = provider, described \\ nil, list \\ nil) do
    list = list || model_list(provider.provider_kind)

    {models, default_model_id} =
      case described || Connections.provider(provider) do
        {:ok, %Provider{} = description} ->
          {Connections.provider_models(description), Connections.default_model(description)}

        {:error, _reason} ->
          {[], nil}
      end

    %{
      default_model_id: default_model_id,
      models:
        Enum.map(models, fn model ->
          effort = model["effort"] || []
          %{model_id: model["id"], effort: if(effort == [], do: nil, else: effort)}
        end),
      listed: Map.new(list.models, fn {id, model} -> {id, model["effort"] || []} end),
      families: list.families
    }
  end

  defp model_list(kind), do: Map.fetch!(ModelList.read([kind]), kind)

  # The providers `rows` as the resolution reads them (`resolution_provider/3`), by row
  # id, with one read of the model lists.
  defp resolution_providers(rows) do
    lists = ModelList.read(Enum.map(rows, & &1.provider_kind))
    Map.new(rows, &{&1.id, resolution_provider(&1, nil, lists[&1.provider_kind])})
  end

  @doc false
  # suggestions/3 is the models that Workspace settings › Model offers for the model
  # provider `provider` and the runs of `runtime`, each a map of `id`, `title`, `effort`
  # and `offered`: the models of the provider's model list
  # (`Apiary.ModelChoices.ModelList`), by family. Each family has its newest model first,
  # as "Claude Opus (latest)", whose `id` is `family_value/1` of the family, then its
  # models in the order of their id; the families are in the order of their first model's
  # id, and a model with no family is alone. The provider's default model
  # (`Connections.default_model/1`) comes before the other models of its family, and its
  # family before the others. A default model the list lacks comes first all the same, with
  # the description's title, as a choice with no model runs it. A model's effort is its
  # offered effort values. `offered` is false for a model the list no longer has, and for a
  # family with no other: the page shows one only where it is chosen already. Given a
  # provider of the catalogue (`Apiary.Kinds.Provider`), the same for a provider not added
  # yet, from its description, as the set-up's Model step offers them. `list` is the model
  # list of the provider's kind, read once by a caller of several, or nil to read it here.
  @spec suggestions(Connection.t() | Provider.t(), Runtime.t(), ModelList.t() | nil) :: [
          %{id: String.t(), title: String.t(), effort: [String.t()], offered: boolean}
        ]
  def suggestions(provider, runtime, list \\ nil)

  def suggestions(%Provider{name: kind} = provider, %Runtime{} = runtime, list),
    do: suggested(list || model_list(kind), provider, runtime)

  def suggestions(%Connection{provider_kind: kind} = provider, %Runtime{} = runtime, list),
    do: suggested(list || model_list(kind), provider, runtime)

  defp suggested(list, provider, runtime) do
    described = Map.new(Connections.provider_models(provider), &{&1["id"], &1})
    default = Connections.default_model(provider)

    models =
      for {id, model} <- with_default(list.models, default, described) do
        effort = if known = described[id], do: known["effort"], else: model["effort"]

        %{
          id: id,
          title: model["title"],
          effort: Resolution.offered(effort, runtime.effort_values),
          offered: id == default or Listed.offered?(model),
          family: model["family"]
        }
      end

    # The default model before the others.
    first = &{&1.id != default, &1.id}

    models
    |> Enum.group_by(&(&1.family || {:alone, &1.id}))
    |> Enum.map(fn {family, models} -> {family, Enum.sort_by(models, first)} end)
    |> Enum.sort_by(fn {_family, [model | _]} -> first.(model) end)
    |> Enum.flat_map(fn {family, models} -> newest(family, models, list.families) ++ models end)
    |> Enum.map(&Map.delete(&1, :family))
  end

  # `models`, those of a model list by id, with the provider's default model, by the
  # description's title where the list lacks it.
  defp with_default(models, nil, _described), do: models

  defp with_default(models, default, described),
    do: Map.put_new(models, default, %{"title" => described[default]["title"]})

  # The newest model of `family`, whose models are `models`, as the page offers it: none
  # for a family with no newest model.
  defp newest(family, models, families) do
    case Enum.find(models, &(&1.id == families[family])) do
      nil ->
        []

      model ->
        [
          %{
            id: family_value(family),
            title: family_title(family, model.title),
            effort: model.effort,
            offered: Enum.any?(models, & &1.offered)
          }
        ]
    end
  end

  # The name of the newest model of the family `family`, whose title is `title`.
  defp family_title(family, title),
    do: pgettext("model", "%{family} (latest)", family: Listed.name(family, title))

  @doc false
  # family_value/1 is the family `family` as the value of a Model field, beside the model
  # ids: no model id starts with `~`.
  @spec family_value(String.t()) :: String.t()
  def family_value(family), do: "~" <> family

  @doc false
  # model_value/1 is the model or the family that `entry`, a tier of a stored tier map,
  # chooses, as the value of a Model field (`family_value/1`); nil for none.
  @spec model_value(term) :: String.t() | nil
  def model_value(entry) do
    case Resolution.entry(entry) do
      %{"model" => model_id} -> model_id
      %{"family" => family} -> family_value(family)
      nil -> nil
    end
  end

  @doc false
  # value_entry/1 is the entry of a tier map that chooses `value`, the value of a Model
  # field: the reverse of `model_value/1`.
  @spec value_entry(String.t()) :: %{String.t() => String.t()}
  def value_entry("~" <> family), do: %{"family" => family}
  def value_entry(model_id), do: %{"model" => model_id}

  @doc false
  # shown_model/2 is the model of `choice`, a choice of the model provider `provider`, as
  # the set-up's Model step shows it chosen: the title of its thinking tier's model or
  # family, else of its model, among `suggestions/3`; else of the provider's default
  # model, for a choice with no model or one the list does not have; the id for a model
  # with no title. nil for a provider with no model to suggest.
  @spec shown_model(Connection.t(), ModelChoice.t()) :: String.t() | nil
  def shown_model(%Connection{} = provider, %ModelChoice{} = choice) do
    models = suggestions(provider, default_runtime())
    chosen = model_value((choice.tiers || %{})["thinking"]) || choice.model_id
    default = Connections.default_model(provider)

    case Enum.find(models, &(&1.id == chosen)) || Enum.find(models, &(&1.id == default)) do
      %{id: id, title: title} -> title || id
      nil -> nil
    end
  end

  ## Writing

  @doc false
  # put_choice/3 sets the choice at `place` (`model_choice.write`; `provider.write` for
  # the organisation's default), replacing what the place had: `attrs` has `runtime`, the
  # name of a runtime of the catalogue, `provider`, the public id of a model provider of
  # the organisation, whose keys runs take, `model`, a model id, `effort`, one of that
  # model's offered effort values, `tiers`, a map of tiers, `fallbacks`, a list in order
  # of maps of `provider`, `runtime` and `tiers`, and, at the
  # workspace, `locked`. `provider` is needed, and at levels 4, 5 and 6 `tiers` with every
  # tier; the rest may be left out. Left out, `fallbacks` keeps the place's, but a
  # fallback of the chosen provider, which is dropped. Sent, a fallback of the chosen
  # provider is dropped too where the place's choice has another provider, or none.
  # `{:ok, choice}`, or `{:error, refusal}`: a changeset with the reason on its field (the
  # moduledoc). `chain` is "organisation" by default; any other chain is
  # `{:error, :not_found}`.
  @spec put_choice(Scope.t(), place, map, String.t()) ::
          {:ok, ModelChoice.t()} | {:error, Access.reason() | Ecto.Changeset.t()}
  def put_choice(%Scope{} = scope, place, attrs, chain \\ "organisation") when is_map(attrs) do
    write(scope, place, chain, fn scope, at ->
      {attrs, stored} = with_kept_fallbacks(attrs, at)
      at = Map.put(at, :kept_fallbacks, stored)
      changeset = input(attrs, at)

      with {:ok, provider} <- hold_provider(changeset, at.organisation, at.chain),
           {:ok, values} <- checked(changeset, provider, Map.put(at, :scope, scope)) do
        current = lock_choice_row(at)
        save(scope, at, current, provider, values)
      end
    end)
  end

  # `{attrs, stored}`: `attrs` with the place's fallbacks where they send none, as a save
  # sends them, but a fallback of the provider `attrs` chooses: that provider is no
  # fallback of itself; `stored`, where the fallbacks are the place's, their providers'
  # public ids in their order, else nil. A
  # workflow's choice (levels 2 and 4) keeps none: a save of it with no fallbacks removes
  # those stored before. Read under the place's lock (`hold_place/4`): the workspace's
  # row, or the organisation's integrations lock for its default, so no other save of the
  # place runs meanwhile.
  defp with_kept_fallbacks(attrs, at) do
    if Map.has_key?(attrs, :fallbacks) or Map.has_key?(attrs, "fallbacks") or
         at.level in [2, 4] do
      {attrs, nil}
    else
      chosen = attrs[:provider] || attrs["provider"]

      case Repo.one(from c in at_place(at), preload: [fallbacks: :connection]) do
        %ModelChoice{fallbacks: [_ | _] = fallbacks} ->
          kept =
            for fallback <- fallbacks,
                fallback.connection.public_id != chosen,
                do: %{
                  "provider" => fallback.connection.public_id,
                  "runtime" => fallback.runtime,
                  "tiers" => fallback.tiers
                }

          stored = Enum.map(fallbacks, & &1.connection.public_id)
          {attrs |> stringify() |> Map.put("fallbacks", kept), stored}

        _none ->
          {attrs, nil}
      end
    end
  end

  @doc false
  # lock_choice/2 locks the workspace's choice at `place`, `:workspace` or
  # `{:workspace, workflow}`, against the levels below it (`model_choice.write`):
  # `{:ok, choice}`, or `{:error, reason}`, `:not_found` for a place with no choice.
  @spec lock_choice(Scope.t(), place) :: {:ok, ModelChoice.t()} | {:error, Access.reason()}
  def lock_choice(%Scope{} = scope, place), do: set_locked(scope, place, true)

  @doc false
  # unlock_choice/2 unlocks the workspace's choice at `place` (`model_choice.write`).
  @spec unlock_choice(Scope.t(), place) :: {:ok, ModelChoice.t()} | {:error, Access.reason()}
  def unlock_choice(%Scope{} = scope, place), do: set_locked(scope, place, false)

  defp set_locked(scope, place, locked) do
    write(scope, place, "organisation", fn scope, at ->
      case {at.level in [4, 5], lock_choice_row(at)} do
        {true, %ModelChoice{locked: ^locked} = current} ->
          {:ok, current}

        {true, %ModelChoice{} = current} ->
          change = if locked, do: "choice_locked", else: "choice_unlocked"

          with {:ok, updated} <-
                 current
                 |> change(locked: locked, updated_by_id: scope.user && scope.user.id)
                 |> Repo.update(),
               {:ok, _entry} <-
                 record(scope, at, updated, change, %{
                   before: %{locked: current.locked},
                   after: %{locked: locked}
                 }),
               do: {:ok, updated}

        _none ->
          {:error, :not_found}
      end
    end)
  end

  @doc false
  # delete_choice/2 removes the choice at `place` (`model_choice.write`; `provider.write`
  # for the organisation's default): `{:ok, choice}`, as it was, or `{:error, reason}`,
  # `:not_found` for a place with no choice. `chain` is as `put_choice/4` takes it.
  @spec delete_choice(Scope.t(), place, String.t()) ::
          {:ok, ModelChoice.t()} | {:error, Access.reason()}
  def delete_choice(%Scope{} = scope, place, chain \\ "organisation") do
    write(scope, place, chain, fn scope, at ->
      case lock_choice_row(at) do
        %ModelChoice{} = current ->
          current = Repo.preload(current, fallbacks: :connection)

          with {:ok, deleted} <- Repo.delete(current),
               {:ok, _entry} <-
                 record(scope, at, deleted, "choice_removed", %{before: audited(current)}),
               do: {:ok, deleted}

        nil ->
          {:error, :not_found}
      end
    end)
  end

  @doc false
  # delete_unkept/3 deletes the model choices of level 4 of `workspace` whose workflow is
  # not in `kept`, the workflows the workspace keeps (`Apiary.Processes.kept_workflows/1`),
  # as its caller gives them, each with a
  # `choice_removed` entry as `scope`, with `details.cause` `workflow_not_in_use`. It asks
  # no action: the change that leaves the workflow unused, a save of the process, the
  # close of a work item or the end of a run, is the cause. The caller holds the
  # workspace's row `FOR NO KEY UPDATE`, in its transaction.
  @spec delete_unkept(Scope.t(), Workspace.t(), MapSet.t(String.t())) :: :ok | {:error, term}
  def delete_unkept(%Scope{} = scope, %Workspace{} = workspace, %MapSet{} = kept) do
    organisation = Repo.get!(Organisation, workspace.organisation_id)

    from(c in ModelChoice,
      where:
        c.workspace_id == ^workspace.id and is_nil(c.target_id) and not is_nil(c.workflow) and
          c.chain == "organisation" and c.workflow not in ^MapSet.to_list(kept),
      order_by: c.id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn choice, :ok ->
      at = %{
        level: 4,
        chain: "organisation",
        organisation: organisation,
        workspace: workspace,
        target: nil,
        workflow: choice.workflow,
        action: :"model_choice.write"
      }

      case delete_leftover(scope, at, choice) do
        {:ok, _entry} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp delete_leftover(scope, at, choice) do
    choice = Repo.preload(choice, fallbacks: :connection)
    before = audited(choice)

    with {:ok, deleted} <- Repo.delete(choice) do
      details =
        %{change: "choice_removed", level: 4, name: place_name(at), workflow: at.workflow}
        |> Map.put(:cause, "workflow_not_in_use")

      Audit.record(Repo, scope, at.action, deleted, %{before: before, details: details})
    end
  end

  # A write at one place, in one transaction under the locks of the moduledoc: `fun` of
  # the scope, read again, and the place, `at`, once the scope may write there.
  defp write(scope, place, chain, fun) do
    with :ok <- shown(scope),
         {:ok, holder, workflow} <- place(place),
         :ok <- chain_place(chain, holder) do
      Repo.transact(fn ->
        :ok = Access.lock_places(scope)

        with {:ok, scope, at} <- hold_place(scope, holder, workflow, chain),
             {:ok, value} <- fun.(scope, at),
             do: {:ok, {value, waiting_runs(at)}}
      end)
      |> case do
        {:ok, {value, runs}} ->
          :ok = Apiary.Dispatches.refresh_model_providers(runs)
          {:ok, value}

        error ->
          error
      end
    end
  end

  # The waiting runs whose model providers a write at `at` may change: those of the
  # place's workspace, or of its organisation for the organisation's default.
  defp waiting_runs(%{workspace: %Workspace{id: id}}), do: {:workspace, id}
  defp waiting_runs(%{organisation: %Organisation{id: id}}), do: {:organisation, id}

  # Only the organisation's chain is read and written.
  defp chain_place("organisation", _holder), do: :ok
  defp chain_place(_chain, _holder), do: {:error, :not_found}

  defp chain_readable("organisation"), do: :ok
  defp chain_readable(_chain), do: {:error, :not_found}

  defp place({holder, workflow}) when holder != :organisation and is_binary(workflow) do
    if workflow?(workflow), do: {:ok, holder, workflow}, else: {:error, :not_found}
  end

  defp place({_holder, _workflow}), do: {:error, :not_found}
  defp place(holder), do: {:ok, holder, nil}

  defp workflow?(name), do: is_binary(name) and Regex.match?(@workflow, name)

  defp hold_place(
         %Scope{organisation: %Organisation{} = organisation} = scope,
         :organisation,
         nil,
         "organisation"
       ) do
    scope = Access.reload(scope, lock: :share)

    with :ok <- Access.check(scope, :"provider.write", organisation) do
      :ok = Connections.lock(organisation.id)

      {:ok, scope,
       %{
         level: 6,
         chain: "organisation",
         organisation: organisation,
         workspace: nil,
         target: nil,
         workflow: nil,
         action: :"provider.write"
       }}
    end
  end

  defp hold_place(%Scope{workspace: %Workspace{id: id}} = scope, holder, workflow, "organisation")
       when holder != :organisation do
    case Repo.one(
           from w in Workspace,
             where: w.id == ^id and w.organisation_id == ^scope.organisation.id,
             lock: "FOR NO KEY UPDATE"
         ) do
      %Workspace{} = workspace ->
        scope = Access.reload(scope, lock: :share)

        with {:ok, target} <- target(scope, holder),
             :ok <- Access.check(scope, :"model_choice.write", target || workspace) do
          {:ok, scope,
           %{
             level: level(target, workflow),
             chain: "organisation",
             organisation: scope.organisation,
             workspace: workspace,
             target: target,
             workflow: workflow,
             action: :"model_choice.write"
           }}
        end

      nil ->
        {:error, :not_found}
    end
  end

  defp hold_place(_scope, _holder, _workflow, _chain), do: {:error, :not_found}

  defp level(nil, nil), do: 5
  defp level(nil, _workflow), do: 4
  defp level(%Target{}, nil), do: 3
  defp level(%Target{}, _workflow), do: 2

  # The choice at the place, held `FOR UPDATE`, or nil.
  defp lock_choice_row(at) do
    Repo.one(from c in at_place(at), lock: "FOR UPDATE")
  end

  defp at_place(at) do
    query =
      from c in ModelChoice,
        where: c.organisation_id == ^at.organisation.id and c.chain == ^at.chain

    query =
      case at.workspace do
        nil -> where(query, [c], is_nil(c.workspace_id))
        %Workspace{id: id} -> where(query, [c], c.workspace_id == ^id)
      end

    query =
      case at.target do
        nil -> where(query, [c], is_nil(c.target_id))
        %Target{id: id} -> where(query, [c], c.target_id == ^id)
      end

    case at.workflow do
      nil -> where(query, [c], is_nil(c.workflow))
      workflow -> where(query, [c], c.workflow == ^workflow)
    end
  end

  defp save(scope, at, current, provider, values) do
    current = current && Repo.preload(current, fallbacks: :connection)
    {fallbacks, values} = Map.pop(values, :fallbacks, [])
    {dropped, values} = Map.pop(values, :dropped_fallbacks, [])
    row = current || %ModelChoice{}
    before = current && audited(current)

    # A save that does not send `locked` keeps the lock the place has.
    values =
      if is_nil(values.locked),
        do: %{values | locked: row.locked},
        else: values

    changes =
      Map.merge(values, %{
        organisation_id: at.organisation.id,
        workspace_id: at.workspace && at.workspace.id,
        target_id: at.target && at.target.id,
        workflow: at.workflow,
        chain: at.chain,
        connection_id: provider && provider.id,
        updated_by_id: scope.user && scope.user.id
      })

    changes =
      if current, do: changes, else: Map.put(changes, :created_by_id, scope.user && scope.user.id)

    after_ =
      row
      |> struct(changes)
      |> audited(provider)
      |> Map.put(:fallbacks, Enum.map(fallbacks, &audited_fallback/1))

    cond do
      current && before == after_ ->
        {:ok, current}

      true ->
        # A change of the fallbacks alone changes the choice's row too: who changed it,
        # and when.
        changeset =
          row
          |> change(changes)
          |> force_change(:updated_by_id, scope.user && scope.user.id)

        with {:ok, saved} <- Repo.insert_or_update(changeset),
             {:ok, saved} <- put_fallbacks(saved, fallbacks),
             {:ok, _entry} <-
               record(
                 scope,
                 at,
                 saved,
                 if(current, do: "choice_changed", else: "choice_set"),
                 %{before: before, after: after_},
                 if(dropped != [], do: %{dropped_fallbacks: dropped}, else: %{})
               ) do
          {:ok, saved}
        end
    end
  end

  # The choice's fallbacks, written again in the order of `fallbacks`, from 0: the choice
  # with them, each with its provider.
  defp put_fallbacks(%ModelChoice{} = choice, fallbacks) do
    Repo.delete_all(from f in Fallback, where: f.model_choice_id == ^choice.id)
    now = DateTime.utc_now()

    rows =
      for {fallback, position} <- Enum.with_index(fallbacks) do
        %{
          id: Ecto.UUID.generate(),
          organisation_id: choice.organisation_id,
          model_choice_id: choice.id,
          position: position,
          connection_id: fallback.connection.id,
          runtime: fallback.runtime,
          tiers: tiers_of(fallback.tiers),
          inserted_at: now,
          updated_at: now
        }
      end

    if rows != [], do: Repo.insert_all(Fallback, rows)
    {:ok, Repo.preload(choice, [fallbacks: :connection], force: true)}
  end

  # What the trail keeps of a choice: its fields, and its fallbacks in their order.
  defp audited(%ModelChoice{} = choice, provider \\ :loaded) do
    provider =
      case provider do
        :loaded -> choice.connection_id && Repo.get(Connection, choice.connection_id)
        provider -> provider
      end

    %{
      runtime: choice.runtime,
      provider: provider && provider.public_id,
      model: choice.model_id,
      effort: choice.effort,
      tiers: choice.tiers,
      locked: choice.locked,
      fallbacks:
        for(
          %Fallback{} = fallback <- loaded_fallbacks(choice),
          do:
            audited_fallback(%{
              connection: fallback.connection,
              runtime: fallback.runtime,
              tiers: fallback.tiers
            })
        )
    }
  end

  defp loaded_fallbacks(%ModelChoice{fallbacks: %Ecto.Association.NotLoaded{}, id: nil}), do: []

  defp loaded_fallbacks(%ModelChoice{fallbacks: %Ecto.Association.NotLoaded{}} = choice),
    do: Repo.preload(choice, fallbacks: :connection).fallbacks

  defp loaded_fallbacks(%ModelChoice{fallbacks: fallbacks}), do: fallbacks

  defp audited_fallback(%{connection: %Connection{public_id: id}} = fallback),
    do: %{provider: id, runtime: fallback.runtime, tiers: tiers_of(fallback.tiers)}

  # `more`, such as `dropped_fallbacks`, goes into the details: the providers of the
  # fallbacks that the save dropped with no error, of the place's stored ones where the
  # save kept them, else of the sent ones, such as those of the chosen provider's key
  # group.
  defp record(scope, at, choice, change, data, more \\ %{}) do
    details =
      %{change: change, level: at.level, name: place_name(at)}
      |> Map.merge(more)
      |> put_present(:workflow, at.workflow)
      |> put_present(:target_id, at.target && at.target.id)

    Audit.record(Repo, scope, at.action, choice, Map.put(data, :details, details))
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp place_name(%{target: %Target{} = target}), do: target_name(target)
  defp place_name(%{workspace: %Workspace{name: name}}), do: name
  defp place_name(%{organisation: %Organisation{name: name}}), do: name

  defp target_name(%Target{system: system, path: path}), do: "#{system}/#{path}"

  ## The checks

  # The changeset of what `attrs` sends for a choice at `at`: the formats, and what goes
  # with what. The rest asks the provider (`checked/3`).
  defp input(attrs, at) do
    types = %{
      runtime: :string,
      provider: :string,
      model: :string,
      effort: :string,
      tiers: :map,
      fallbacks: {:array, :map},
      locked: :boolean
    }

    fields = if at.level in [4, 5], do: Map.keys(types), else: Map.keys(types) -- [:locked]

    {%{}, types}
    |> cast(stringify(attrs), fields)
    |> update_change(:tiers, &without_blanks/1)
    |> validate_format(:model, @model_id, message: model_rule())
    |> validate_format(:effort, @effort, message: effort_rule())
    |> validate_runtime()
    |> validate_required([:provider])
    |> needs(:model, [:effort])
    |> validate_tiers()
    |> every_tier(at.level)
    |> validate_fallbacks(at.level)
    |> Map.put(:action, :validate)
  end

  # The tiers in the order the Model page design shows them: `Resolution.tiers/0`
  # reversed, `thinking` first. A tier refusal names the first refused tier in this
  # order, or its model.
  defp page_tiers, do: Enum.reverse(Resolution.tiers())

  # At levels 4, 5 and 6, a tier map with every tier: the first missing one, in the order
  # of `page_tiers/0`, is refused by its name (`tier_name/1`), unless the tier map is
  # refused already.
  defp every_tier(changeset, level) when level in [4, 5, 6] do
    tiers = get_field(changeset, :tiers) || %{}
    missing = Enum.reject(page_tiers(), &Map.has_key?(tiers, &1))

    if missing == [] or Keyword.has_key?(changeset.errors, :tiers),
      do: changeset,
      else:
        add_error(
          changeset,
          :tiers,
          dgettext_noop("errors", "Choose a model for each tier: %{tier} has none."),
          on_tier(hd(missing), :model)
        )
  end

  defp every_tier(changeset, _level), do: changeset

  @fallback_types %{provider: :string, runtime: :string, tiers: :map}

  # Each fallback's formats: a provider, a runtime of the catalogue, and every tier, as
  # the choice's at level 5. The fallbacks go on as maps of `provider`, `runtime` and
  # `tiers`. A workflow's choice (levels 2 and 4) has none.
  defp validate_fallbacks(changeset, level) do
    case get_field(changeset, :fallbacks) do
      nil ->
        changeset

      [] ->
        changeset

      [_ | _] when level in [2, 4] ->
        add_error(
          changeset,
          :fallbacks,
          dgettext_noop(
            "errors",
            "Remove the fallbacks: a workflow's model choice uses the workspace's fallbacks."
          )
        )

      fallbacks ->
        rows = Enum.map(fallbacks, &fallback_row/1)

        changeset =
          rows
          |> Enum.with_index()
          |> Enum.reduce(changeset, fn {row, index}, changeset ->
            fallback_errors(changeset, row, index)
          end)

        put_change(changeset, :fallbacks, Enum.map(rows, &fallback_values/1))
    end
  end

  defp fallback_row(attrs) do
    {%{}, @fallback_types}
    |> cast(stringify(attrs), Map.keys(@fallback_types))
    |> update_change(:tiers, &without_blanks/1)
    |> validate_required([:provider, :runtime])
    |> validate_runtime()
    |> validate_tiers()
    |> every_tier(5)
  end

  defp fallback_values(row),
    do: Map.new(Map.keys(@fallback_types), &{&1, get_field(row, &1)})

  # The refusals of the fallback at `index`, each on `fallbacks`, with its index: a
  # refusal of its tiers with the bindings a refusal of `tiers` has (`tier` and `field`),
  # any other with its field (`field`).
  defp fallback_errors(changeset, row, index) do
    Enum.reduce(Enum.reverse(row.errors), changeset, fn
      {:tiers, {message, keys}}, changeset ->
        add_error(changeset, :fallbacks, message, keys ++ [fallback: index])

      {field, {message, keys}}, changeset ->
        add_error(changeset, :fallbacks, message, keys ++ [fallback: index, field: field])
    end)
  end

  # A runtime the catalogue has.
  defp validate_runtime(changeset) do
    validate_change(changeset, :runtime, fn :runtime, name ->
      case Runtimes.fetch(name) do
        {:ok, _runtime} ->
          []

        :error ->
          [
            runtime:
              {dgettext_noop(
                 "errors",
                 "Choose one of the offered runtimes: %{runtime} is not one of them."
               ), runtime: name}
          ]
      end
    end)
  end

  # The runtime of the choice `changeset` sends: the one it names, else the default.
  defp runtime_of(changeset) do
    case runtime(get_field(changeset, :runtime)) do
      {:ok, runtime} -> runtime
      :error -> default_runtime()
    end
  end

  defp stringify(attrs) when is_map(attrs),
    do: Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

  defp stringify(_attrs), do: %{}

  # A tier map as a form posts it: a tier whose model is blank is left out, and so is a
  # blank effort; nil where no tier is left.
  defp without_blanks(tiers) do
    kept =
      Enum.reduce(tiers, %{}, fn {tier, entry}, kept ->
        case without_blank(entry) do
          nil -> kept
          entry -> Map.put(kept, tier, entry)
        end
      end)

    if kept == %{}, do: nil, else: kept
  end

  defp without_blank(model) when is_binary(model), do: if(blank?(model), do: nil, else: model)

  defp without_blank(%{} = entry) do
    entry = stringify(entry)

    cond do
      blank?(entry["model"]) or blank?(entry["family"]) -> nil
      blank?(entry["effort"]) -> Map.delete(entry, "effort")
      true -> entry
    end
  end

  defp without_blank(entry), do: entry

  defp blank?(value), do: is_binary(value) and String.trim(value) == ""

  # `field` is required once any of `with` is given.
  defp needs(changeset, field, with) do
    if Enum.any?(with, &get_field(changeset, &1)),
      do: validate_required(changeset, [field]),
      else: changeset
  end

  # Each tier's form, as `tier_errors/1` checks it.
  defp validate_tiers(changeset),
    do: validate_change(changeset, :tiers, fn :tiers, tiers -> tier_errors(tiers) end)

  @doc false
  # tier_errors/1 is the refusals a save gives the form of `tiers`, a map of tiers, before
  # it reads a provider: each tier in the order of `page_tiers/0`, then any key that is no
  # tier, with one refusal for each refused tier, `{:tiers, {message, bindings}}`, with
  # the tier's name (`tier`) and the field it is about (`field`, `:model` or `:effort`).
  # A form checks the tiers with it before a save, with the save's rules.
  @spec tier_errors(map) :: [{:tiers, {String.t(), keyword}}]
  def tier_errors(tiers) when is_map(tiers) do
    tiers
    |> Enum.sort_by(fn {tier, _entry} -> Enum.find_index(page_tiers(), &(&1 == tier)) || 3 end)
    |> Enum.flat_map(fn {tier, entry} -> tier_error(tier, entry) end)
  end

  defp tier_error(tier, entry) do
    cond do
      tier not in Resolution.tiers() ->
        [
          tiers:
            {dgettext_noop("errors", "Use light, balanced or thinking: %{tier} is not a tier."),
             tier: to_string(tier)}
        ]

      not chooses?(tier_entry(entry)) ->
        [tiers: {model_rule(), on_tier(tier, :model)}]

      not (is_nil(tier_entry(entry)["effort"]) or
               Regex.match?(@effort, tier_entry(entry)["effort"])) ->
        [tiers: {effort_rule(), on_tier(tier, :effort)}]

      true ->
        []
    end
  end

  defp chooses?(%{"model" => model_id}), do: Regex.match?(@model_id, model_id)
  defp chooses?(%{"family" => family}), do: Regex.match?(Listed.family_format(), family)
  defp chooses?(nil), do: false

  # The bindings that place a refusal of the tiers: the tier's name, as `tier_name/1`
  # gives it, and the field it is about.
  defp on_tier(tier, field), do: [tier: tier_name(tier), field: field]

  # A tier's entry as a map of `model` or `family`, and `effort`: a model id alone is its
  # model; an entry of any other shape, or with other keys, is nil.
  defp tier_entry(model) when is_binary(model), do: %{"model" => model}

  defp tier_entry(%{} = entry) do
    entry = for {key, value} <- stringify(entry), value != nil, into: %{}, do: {key, value}

    if Enum.sort(Map.keys(entry) -- ["effort"]) in [["family"], ["model"]] and
         Enum.all?(Map.values(entry), &is_binary/1),
       do: entry
  end

  defp tier_entry(_entry), do: nil

  defp model_rule,
    do:
      dgettext_noop(
        "errors",
        "Use 1 to 200 ASCII letters, digits and punctuation with no space, starting with a letter or a digit."
      )

  defp effort_rule,
    do:
      dgettext_noop(
        "errors",
        "Use 1 to 32 lower-case letters, digits and hyphens, starting with a letter, such as high."
      )

  # The provider `changeset` names, a model provider of the chain `chain`, read
  # with its workspaces and its keys' secret, its row locked `FOR SHARE`:
  # `{:ok, provider}`, `{:ok, nil}` for none named, or the changeset with the reason on
  # `provider`.
  defp hold_provider(%Ecto.Changeset{valid?: false} = changeset, _organisation, _chain),
    do: {:error, changeset}

  defp hold_provider(changeset, %Organisation{id: organisation_id}, chain) do
    case get_field(changeset, :provider) do
      nil ->
        {:ok, nil}

      public_id ->
        query =
          from c in Connection,
            where:
              c.organisation_id == ^organisation_id and c.public_id == ^public_id and
                not is_nil(c.provider_kind) and c.chain == ^chain,
            lock: "FOR SHARE"

        case Repo.one(query) do
          %Connection{} = provider ->
            {:ok, Repo.preload(provider, [:workspaces, :secret])}

          nil ->
            {:error, add_error(changeset, :provider, "is invalid")}
        end
    end
  end

  # Every check of the moduledoc that asks the provider, on a changeset `input/2` gave:
  # `{:ok, values}`, the columns to store, or the changeset with each reason.
  defp checked(changeset, provider, at) do
    runtime = runtime_of(changeset)
    sent = get_field(changeset, :fallbacks) || []

    changeset =
      changeset
      |> check_provider(provider, at, runtime)
      |> check_model(provider, runtime)
      |> check_tiers(provider, runtime)
      |> check_fallbacks(provider, at)

    if changeset.valid? do
      {:ok,
       %{
         runtime: get_field(changeset, :runtime),
         model_id: get_field(changeset, :model),
         effort: get_field(changeset, :effort),
         tiers: tiers_of(get_field(changeset, :tiers)),
         locked: get_field(changeset, :locked),
         fallbacks: get_field(changeset, :fallbacks) || [],
         dropped_fallbacks: dropped_fallbacks(at, sent, get_field(changeset, :fallbacks) || [])
       }}
    else
      {:error, changeset}
    end
  end

  # The public ids of the providers of the fallbacks that a save drops with no error
  # (`with_kept_fallbacks/2`, `check_fallbacks/3`), in their order: of the place's stored
  # fallbacks where the save kept them, else of `sent`, those not in `checked`.
  defp dropped_fallbacks(at, sent, checked) do
    from = Map.get(at, :kept_fallbacks) || Enum.map(sent, & &1.provider)
    from -- Enum.map(checked, & &1.provider)
  end

  defp tiers_of(nil), do: nil
  defp tiers_of(tiers), do: Map.new(tiers, fn {tier, entry} -> {tier, tier_entry(entry)} end)

  defp check_provider(changeset, nil, _at, _runtime), do: changeset

  defp check_provider(changeset, %Connection{} = provider, at, runtime) do
    with :ok <- applies(provider, at),
         {:ok, description} <- description(provider, runtime),
         :ok <- serves(description, runtime) do
      changeset
    else
      {:error, {message, bindings}} -> add_error(changeset, :provider, message, bindings)
    end
  end

  # A provider whose keys are a workspace's secret reaches that workspace alone, so the
  # organisation's default (level 6), which every workspace's runs may read, refuses it.
  defp applies(%Connection{secret: %{workspace_id: workspace_id}}, %{workspace: nil} = at)
       when is_binary(workspace_id) do
    workspace =
      Repo.one(
        from w in Workspace,
          where: w.id == ^workspace_id and w.organisation_id == ^at.organisation.id
      )

    {:error,
     {dgettext_noop(
        "errors",
        "To share this provider, add it again with “Available to every workspace in %{organisation}” on. Its key is a secret of %{workspace}."
      ), organisation: at.organisation.name, workspace: workspace && workspace.name}}
  end

  defp applies(_provider, %{workspace: nil}), do: :ok
  defp applies(%Connection{applies_to: "all"}, _at), do: :ok

  defp applies(%Connection{} = provider, %{workspace: %Workspace{id: id}}) do
    if Enum.any?(provider.workspaces, &match?(%ConnectionWorkspace{workspace_id: ^id}, &1)),
      do: :ok,
      else:
        {:error,
         {dgettext_noop(
            "errors",
            "Choose another provider: %{provider} is not used in this workspace."
          ), provider: provider.name}}
  end

  # The catalogue's entry of the provider's kind (`Connections.provider/1`); a provider
  # whose settings no longer fit it, whose kind the catalogue no longer has, or whose
  # settings check ran out of time or crashed serves nothing, and a choice of it fails as
  # one of a provider that serves no format.
  defp description(%Connection{} = provider, runtime) do
    case Connections.provider(provider) do
      {:ok, description} -> {:ok, description}
      {:error, _changed} -> {:error, format_refusal(provider.name, runtime)}
    end
  end

  @doc false
  # serves/2 is whether `provider` of the catalogue, under the name `name`, serves
  # `runtime` (`Apiary.Kinds.Providers.serve/2`): `:ok`, or the refusal on `provider`.
  @spec serves(Provider.t(), Apiary.Kinds.Runtime.t(), String.t() | nil) ::
          :ok | {:error, {String.t(), keyword}}
  def serves(%Provider{} = provider, runtime, name \\ nil) do
    name = name || provider.title

    case Providers.serve(provider, runtime) do
      :ok ->
        :ok

      {:error, :format} ->
        {:error, format_refusal(name, runtime)}

      {:error, :key_variable} ->
        {:error,
         {dgettext_noop(
            "errors",
            "Choose another provider for %{runtime}. %{runtime} has no environment variable for %{provider}'s key with the same authentication."
          ), runtime: runtime.title, provider: name}}
    end
  end

  defp format_refusal(name, runtime),
    do:
      {dgettext_noop(
         "errors",
         "Choose another provider for %{runtime}. %{provider} serves no request format that %{runtime} sends."
       ), runtime: runtime.title, provider: name}

  defp check_model(changeset, nil, _runtime), do: changeset

  defp check_model(changeset, %Connection{} = provider, runtime) do
    case get_field(changeset, :model) do
      nil ->
        changeset

      model_id ->
        described = resolution_provider(provider)

        case effort_error(described, model_id, get_field(changeset, :effort), runtime) do
          nil -> changeset
          {message, bindings} -> add_error(changeset, :effort, message, bindings)
        end
    end
  end

  defp check_tiers(changeset, nil, _runtime), do: changeset

  defp check_tiers(%Ecto.Changeset{valid?: false} = changeset, _provider, _runtime),
    do: changeset

  # Each tier, in the order of `page_tiers/0`: a model of the provider
  # (`Resolution.tier_ok?/2`), then an effort that goes with it. The first refusal is kept,
  # with the tier and the field it is about (`on_tier/2`).
  defp check_tiers(changeset, %Connection{} = provider, runtime) do
    tiers = get_field(changeset, :tiers) || %{}
    described = resolution_provider(provider)

    page_tiers()
    |> Enum.filter(&Map.has_key?(tiers, &1))
    |> Enum.reduce_while(changeset, fn tier, changeset ->
      entry = tier_entry(tiers[tier])
      model_id = Resolution.model_of(described, entry)

      refusal =
        case tier_model_error(described, provider, entry, model_id) do
          {message, bindings} ->
            {message, bindings ++ on_tier(tier, :model)}

          nil ->
            with {message, bindings} <-
                   effort_error(described, model_id, entry["effort"], runtime) do
              bindings = Keyword.put(bindings, :model, chosen_name(provider, entry, model_id))
              {message, bindings ++ on_tier(tier, :effort)}
            end
        end

      case refusal do
        nil -> {:cont, changeset}
        {message, bindings} -> {:halt, add_error(changeset, :tiers, message, bindings)}
      end
    end)
  end

  # What a refusal calls the model `model_id` that `entry` chooses: a family as the Model
  # field shows it, a model by its id.
  defp chosen_name(provider, %{"family" => family}, model_id),
    do: family_title(family, model_list(provider.provider_kind).models[model_id]["title"])

  defp chosen_name(_provider, _entry, model_id), do: model_id

  defp tier_model_error(described, provider, entry, model_id) do
    if model_id && Resolution.tier_ok?(described, model_id),
      do: nil,
      else:
        {dgettext_noop(
           "errors",
           "Choose models of %{provider}: %{model} is not one of its models."
         ), provider: provider.name, model: entry["model"] || entry["family"]}
  end

  # Each fallback, checked as the choice is against its provider, read with
  # `hold_fallback_providers/3`: a provider of the chain that applies, serves the
  # fallback's runtime, and is neither of the choice's key group (the choice's provider,
  # or one of the same kind, chain and settings, `Apiary.ModelKeys.Group.same?/2`, whatever
  # its workspaces) nor of an earlier fallback's key group, checked in that order after
  # the provider, and tiers of that provider whose efforts that runtime offers. Each
  # fallback goes on with its provider (`connection`).
  # Where the save chooses a provider other than the place's, a fallback of the chosen
  # provider's key group is dropped, with no error, as Workspace settings › Model sends
  # the rows it had when the choice moves to one of them. The place's fallbacks, kept by a
  # save that sends none (`with_kept_fallbacks/2`), drop with no error those of the
  # choice's key group and, of several of one other key group, all but the first: a
  # change of a provider's settings, such as a LiteLLM address, can put stored fallbacks
  # in one key group; checked as sent ones are, they would fail every such save, and the
  # Model pages show none of them. Each other fallback keeps its index for its error.
  defp check_fallbacks(changeset, nil, _at), do: changeset

  defp check_fallbacks(changeset, %Connection{} = provider, at) do
    case get_field(changeset, :fallbacks) do
      [_ | _] = fallbacks ->
        held = hold_fallback_providers(fallbacks, at.organisation, at.chain)
        kept? = is_list(Map.get(at, :kept_fallbacks))
        drop_group? = kept? or place_provider_id(at) != provider.id

        start = {changeset, [], taken(%{}, provider)}

        {changeset, checked, _taken} =
          fallbacks
          |> Enum.with_index()
          |> Enum.reject(fn {fallback, _index} ->
            drop_group? and of_group?(provider, held[fallback.provider])
          end)
          |> then(&if(kept?, do: first_of_groups(&1, held), else: &1))
          |> Enum.reduce(start, fn {fallback, index}, acc ->
            check_fallback(acc, fallback, index, held[fallback.provider], at)
          end)

        put_change(changeset, :fallbacks, Enum.reverse(checked))

      _none ->
        changeset
    end
  end

  # Of `fallbacks` with their indexes, the first of each key group of their providers in
  # `held`; one whose provider is gone stays, for its error.
  defp first_of_groups(fallbacks, held) do
    Enum.uniq_by(fallbacks, fn {fallback, index} ->
      case held[fallback.provider] do
        %Connection{provider_kind: kind} = provider when is_binary(kind) ->
          Group.identity(provider)

        _gone ->
          {:index, index}
      end
    end)
  end

  # Whether `other`, a fallback's provider, is of the key group of `provider`, the
  # choice's: the same provider, or one of its kind, chain and settings.
  defp of_group?(%Connection{} = provider, %Connection{} = other),
    do: other.id == provider.id or Group.same?(provider, other)

  defp of_group?(_provider, nil), do: false

  # The row id of the provider of the place's choice, nil for a place with no choice.
  defp place_provider_id(at), do: Repo.one(from c in at_place(at), select: c.connection_id)

  # `{changeset, checked, taken}`: the choice's changeset, the fallbacks checked so far,
  # and the row ids of the providers taken, with `fallback`, at `index`, checked against
  # its provider, nil for none of the chain.
  defp check_fallback({changeset, checked, taken}, fallback, index, nil, _at) do
    row =
      add_error(
        fallback_change(fallback),
        :provider,
        dgettext_noop(
          "errors",
          "Choose another provider for this fallback: its provider no longer exists in this organisation."
        )
      )

    {fallback_errors(changeset, row, index), checked, taken}
  end

  defp check_fallback({changeset, checked, taken}, fallback, index, provider, at) do
    # The runtime is one of the catalogue: `validate_fallbacks/2` returned an error for any
    # other.
    {:ok, runtime} = Runtimes.fetch(fallback.runtime)

    row = fallback |> fallback_change() |> check_provider(provider, at, runtime)

    row =
      cond do
        not row.valid? ->
          row

        Map.has_key?(taken, provider.id) ->
          add_error(
            row,
            :provider,
            dgettext_noop("errors", "Choose another provider: %{provider} is chosen already."),
            provider: provider.name
          )

        chosen = taken[{:group, Group.identity(provider)}] ->
          add_error(
            row,
            :provider,
            dgettext_noop(
              "errors",
              "Choose another provider: %{provider} uses the keys of %{chosen}, which is chosen already."
            ),
            provider: provider.name,
            chosen: chosen
          )

        true ->
          check_tiers(row, provider, runtime)
      end

    if row.valid?,
      do:
        {changeset, [Map.put(fallback, :connection, provider) | checked], taken(taken, provider)},
      else: {fallback_errors(changeset, row, index), checked, taken}
  end

  # `taken` with `provider` chosen: its row id, and its key group by its identity unless
  # an earlier provider of the group took it, each to the name of the provider that took
  # it. The choice's provider takes its key group first, then each fallback in turn.
  defp taken(taken, %Connection{} = provider) do
    taken
    |> Map.put(provider.id, provider.name)
    |> Map.put_new({:group, Group.identity(provider)}, provider.name)
  end

  defp fallback_change(fallback), do: change({%{}, @fallback_types}, fallback)

  # The providers of the fallbacks, by public id: model providers of the chain `chain`,
  # each read with its workspaces and its keys' secret, their rows locked `FOR SHARE` in
  # the order of their ids.
  defp hold_fallback_providers(fallbacks, %Organisation{id: organisation_id}, chain) do
    public_ids = fallbacks |> Enum.map(& &1.provider) |> Enum.uniq()

    Repo.all(
      from c in Connection,
        where:
          c.organisation_id == ^organisation_id and c.public_id in ^public_ids and
            not is_nil(c.provider_kind) and c.chain == ^chain,
        order_by: c.id,
        lock: "FOR SHARE"
    )
    |> Repo.preload([:workspaces, :secret])
    |> Map.new(&{&1.public_id, &1})
  end

  # Why `effort` does not go with the model `model_id` of `provider`, as the resolution
  # reads it, for the runs of `runtime`, or nil: no effort always does; else one of the
  # model's offered effort values.
  defp effort_error(_provider, _model_id, nil, _runtime), do: nil

  defp effort_error(provider, model_id, effort, runtime) do
    offered =
      provider |> Resolution.efforts(model_id) |> Resolution.offered(runtime.effort_values)

    cond do
      effort in offered ->
        nil

      offered == [] ->
        {dgettext_noop(
           "errors",
           "Leave the effort empty: %{model} has no effort values to choose from."
         ), model: model_id}

      true ->
        {dgettext_noop("errors", "Choose one of %{model}'s effort values: %{values}."),
         model: model_id, values: Enum.join(offered, ", ")}
    end
  end

  ## What uses a provider

  @doc false
  # places_using/1 is the places of the choices, at levels 2 to 6, that use the model
  # provider `provider`, as their provider or as one of their fallbacks: each a
  # `t:named_place/0`, the organisation's default first, then by workspace, target and
  # workflow. Read without a lock: it runs while the provider's row is locked `FOR UPDATE`,
  # so no save of a choice of it runs meanwhile.
  #
  # A workflow's choice in a workspace (level 4) that the workspace no longer keeps
  # (`Apiary.Processes.kept_workflows/1`) is left out: `delete_leftovers_using/2` deletes
  # it with the provider.
  @spec places_using(Connection.t()) :: [named_place]
  def places_using(%Connection{} = provider) do
    provider
    |> using()
    |> named()
  end

  @doc false
  # delete_leftovers_using/2 deletes the choices of level 4 that use the model provider
  # `provider`, as their provider or as a fallback, and whose workspace no longer keeps
  # their workflow (`Apiary.Processes.kept_workflows/1`), each with a `choice_removed`
  # entry as `scope`, with `details.cause` `workflow_not_in_use`. A deletion of the
  # provider calls it, under the provider's row `FOR UPDATE`, in its transaction: a choice
  # of a provider that is gone cannot run. So does the removal of the provider's last key,
  # before `move_from/3` moves the choices of the workflows the workspace keeps.
  @spec delete_leftovers_using(Scope.t(), Connection.t()) :: :ok | {:error, term}
  def delete_leftovers_using(%Scope{} = scope, %Connection{} = provider),
    do: delete_leftovers_of(scope, using(provider))

  @doc false
  # move_from/2 points each model choice, at levels 2 to 6, and each fallback that uses the
  # model provider `provider` at the provider that `target` returns for the choice's
  # workspace id, nil for the organisation's default: a connection, or nil for none. A
  # fallback that would then be its choice's provider, or a provider that another of its
  # choice's fallbacks has, is deleted, and the choice's fallbacks are numbered again from 0
  # in their order. Each moved choice records a `choice_changed` entry, as a save of it
  # does, its `before` and `after` with its provider and fallbacks. `{:ok, connections}`,
  # the providers the choices and fallbacks now use, or `{:error, {:last_key,
  # workspace_id}}` for the first place with none, nil for the organisation's default,
  # which writes nothing. It runs while the provider's row is locked `FOR UPDATE`, so no
  # save of a choice of it runs meanwhile.
  @spec move_from(Scope.t(), Connection.t(), (Ecto.UUID.t() | nil -> Connection.t() | nil)) ::
          {:ok, [Connection.t()]} | {:error, term}
  def move_from(%Scope{} = scope, %Connection{id: id} = provider, target)
      when is_function(target, 1) do
    choices =
      Repo.all(
        from c in using(provider),
          order_by: c.id,
          lock: "FOR UPDATE",
          preload: [fallbacks: ^from(f in Fallback, order_by: f.position, preload: :connection)]
      )

    moves = Enum.map(choices, &{&1, target.(&1.workspace_id)})

    case Enum.find(moves, &match?({_choice, nil}, &1)) do
      {choice, nil} ->
        {:error, {:last_key, choice.workspace_id}}

      nil ->
        moved =
          Enum.reduce_while(moves, :ok, fn {choice, to}, :ok ->
            case moved_choice(scope, choice, id, to.id) do
              {:ok, _entry} -> {:cont, :ok}
              {:error, reason} -> {:halt, {:error, reason}}
            end
          end)

        with :ok <- moved,
             do: {:ok, moves |> Enum.map(&elem(&1, 1)) |> Enum.uniq_by(& &1.id)}
    end
  end

  # The choice moved, with the entry of its change: who changed it and when, as a save
  # writes them, and its `before` and `after`.
  defp moved_choice(scope, %ModelChoice{} = choice, from, to) do
    before = audited(choice)
    :ok = move_choice(choice, from, to)

    {1, _rows} =
      Repo.update_all(from(c in ModelChoice, where: c.id == ^choice.id),
        set: [updated_by_id: scope.user && scope.user.id, updated_at: DateTime.utc_now()]
      )

    moved = Repo.preload(Repo.get!(ModelChoice, choice.id), fallbacks: :connection)
    level = ModelChoice.level(moved)

    at = %{
      level: level,
      chain: moved.chain,
      organisation: Repo.get!(Organisation, moved.organisation_id),
      workspace: moved.workspace_id && Repo.get!(Workspace, moved.workspace_id),
      target: moved.target_id && Repo.get!(Target, moved.target_id),
      workflow: moved.workflow,
      action: if(level == 6, do: :"provider.write", else: :"model_choice.write")
    }

    record(scope, at, moved, "choice_changed", %{before: before, after: audited(moved)})
  end

  # The choice, and its fallbacks, from the provider `from` to `to`. The fallbacks that
  # are dropped go first, so no update meets the unique index of a choice's providers, then
  # the moved fallback, then the positions from 0, lowest first, each to a place a fallback
  # before it left.
  defp move_choice(%ModelChoice{} = choice, from, to) do
    provider = if choice.connection_id == from, do: to, else: choice.connection_id

    if provider != choice.connection_id,
      do:
        Repo.update_all(from(c in ModelChoice, where: c.id == ^choice.id),
          set: [connection_id: provider]
        )

    {kept, _seen} =
      Enum.flat_map_reduce(choice.fallbacks, MapSet.new([provider]), fn fallback, seen ->
        now = if fallback.connection_id == from, do: to, else: fallback.connection_id

        if MapSet.member?(seen, now),
          do: {[], seen},
          else: {[{fallback, now}], MapSet.put(seen, now)}
      end)

    kept_ids = Enum.map(kept, fn {fallback, _now} -> fallback.id end)
    dropped = for f <- choice.fallbacks, f.id not in kept_ids, do: f.id
    Repo.delete_all(from f in Fallback, where: f.id in ^dropped)

    for {fallback, now} <- kept, now != fallback.connection_id do
      Repo.update_all(from(f in Fallback, where: f.id == ^fallback.id), set: [connection_id: now])
    end

    for {{fallback, _now}, position} <- Enum.with_index(kept), fallback.position != position do
      Repo.update_all(from(f in Fallback, where: f.id == ^fallback.id), set: [position: position])
    end

    :ok
  end

  defp delete_leftovers_of(scope, query) do
    if Apiary.Stages.on?(), do: delete_leftovers_read(scope, query), else: :ok
  end

  defp delete_leftovers_read(scope, query) do
    choices =
      Repo.all(
        from c in query,
          where: not is_nil(c.workspace_id) and is_nil(c.target_id) and not is_nil(c.workflow),
          order_by: c.id,
          lock: "FOR UPDATE"
      )

    kept = kept_by_workspace(choices)

    choices
    |> Enum.filter(&leftover?(&1, kept))
    |> Enum.reduce_while(:ok, fn choice, :ok ->
      workspace = Repo.get!(Workspace, choice.workspace_id)

      at = %{
        level: 4,
        organisation: nil,
        workspace: workspace,
        target: nil,
        workflow: choice.workflow,
        action: :"model_choice.write"
      }

      case delete_leftover(scope, at, choice) do
        {:ok, _entry} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp using(%Connection{id: id}) do
    from c in ModelChoice,
      where:
        c.connection_id == ^id or
          c.id in subquery(
            from f in Fallback, where: f.connection_id == ^id, select: f.model_choice_id
          )
  end

  # The workflows each workspace of `choices` keeps, by the workspace's id, for the
  # choices of level 4 among them.
  defp kept_by_workspace(choices) do
    ids =
      for %ModelChoice{workspace_id: id, target_id: nil, workflow: workflow} <- choices,
          is_binary(id) and is_binary(workflow),
          uniq: true,
          do: id

    Map.new(ids, &{&1, Apiary.Processes.kept_workflows(&1)})
  end

  # Whether `choice` is a workflow's choice in a workspace (level 4) whose workspace no
  # longer keeps the workflow; `kept` is `kept_by_workspace/1` of the choices read.
  defp leftover?(%ModelChoice{workspace_id: id, target_id: nil, workflow: workflow}, kept)
       when is_binary(id) and is_binary(workflow),
       do: not MapSet.member?(Map.fetch!(kept, id), workflow)

  defp leftover?(%ModelChoice{}, _kept), do: false

  # The places of the choices `query` reads that are no leftover (`leftover?/2`). With the
  # feature `workflow_model` off, none is.
  defp named(query) do
    rows =
      Repo.all(
        from c in query,
          left_join: w in Workspace,
          on: w.id == c.workspace_id,
          left_join: t in Target,
          on: t.id == c.target_id,
          select: %{
            choice: c,
            workspace: w.name,
            workspace_row: w,
            target: fragment("? || '/' || ?", t.system, t.path)
          }
      )

    rows =
      if Apiary.Stages.on?() do
        kept = kept_by_workspace(Enum.map(rows, & &1.choice))
        Enum.reject(rows, &leftover?(&1.choice, kept))
      else
        rows
      end

    # The name each workflow gives in its workspace (`Apiary.Stages.workflow_names/1`),
    # read once per workspace.
    names =
      for(
        %{choice: %{workflow: workflow}, workspace_row: %Workspace{} = w} <- rows,
        is_binary(workflow),
        do: w
      )
      |> Enum.uniq_by(& &1.id)
      |> Map.new(&{&1.id, Apiary.Stages.workflow_names(&1)})

    rows
    |> Enum.map(fn %{choice: choice} = row ->
      %{
        level: ModelChoice.level(choice),
        workspace: row.workspace,
        target: row.target,
        workflow:
          choice.workflow &&
            Apiary.Stages.workflow_name(
              Map.get(names, choice.workspace_id, %{}),
              choice.workflow
            )
      }
    end)
    |> Enum.sort_by(&{&1.level != 6, &1.workspace || "", &1.target || "", &1.workflow || ""})
  end

  @doc false
  # place_words/1 is how a refusal names a place (`t:named_place/0`): the organisation's
  # default, a workspace or a target by its name, and a workflow beside it.
  @spec place_words(named_place) :: String.t()
  def place_words(%{level: 6}), do: gettext("the organisation's default")

  def place_words(%{level: level} = place) when level in [2, 4],
    do: gettext("%{name}, for %{workflow}", name: place_name_of(place), workflow: place.workflow)

  def place_words(place), do: place_name_of(place)

  defp place_name_of(%{level: level, target: target}) when level in [2, 3], do: target
  defp place_name_of(%{workspace: workspace}), do: workspace

  @doc false
  # in_use_words/2 is why the model provider `name` was not removed: the places of the
  # choices that use it (`t:named_place/0`), the first five, then "and N more". Nil for
  # none.
  @spec in_use_words(String.t(), [named_place]) :: String.t() | nil
  def in_use_words(_name, []), do: nil

  def in_use_words(name, places) do
    gettext("Change the model choices that use %{provider} first: %{places}.",
      provider: name,
      places: listed_words(Enum.map(places, &place_words/1))
    )
  end

  @doc false
  # listed_words/1 is `names` joined with commas, the first five, then "and N more";
  # nil for none.
  @spec listed_words([String.t()]) :: String.t() | nil
  def listed_words([]), do: nil

  def listed_words(names) do
    {shown, rest} = Enum.split(names, @shown)

    case length(rest) do
      0 ->
        Enum.join(shown, ", ")

      more ->
        Enum.join(shown, ", ") <>
          " " <>
          ngettext("and %{number} more", "and %{number} more", more, number: Format.number(more))
    end
  end

  ## Helpers

  # Model choices need `factory` and `secrets` shown to the scope.
  defp shown(scope) do
    if Features.visible?(scope, :factory) and Features.visible?(scope, :secrets),
      do: :ok,
      else: {:error, :not_found}
  end

  defp may_read(%Scope{organisation: %Organisation{} = organisation} = scope) do
    with :ok <- Access.authorize(scope, :"connection.read", organisation),
         do: {:ok, organisation}
  end

  defp may_read(_scope), do: {:error, :not_found}

  # The holder's target, read in the scope's workspace: nil for the workspace.
  defp target(_scope, :workspace), do: {:ok, nil}

  defp target(%Scope{workspace: %Workspace{id: workspace_id}} = scope, %Target{id: id})
       when is_binary(id) do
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

  defp target(_scope, _holder), do: {:error, :not_found}
end

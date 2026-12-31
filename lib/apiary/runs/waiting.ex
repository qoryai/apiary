defmodule Apiary.Runs.Waiting do
  @moduledoc false

  # Why a queued run (`Apiary.Runs.Run.queued?/1`) waits, read for its run page from what a
  # claim checks (`Apiary.Dispatches.claim/5`), read without a lock. The first reason that applies:
  #
  #   * `{:member, %{name:, you:}}`, a member has its work item in a program on their computer
  #     (`Apiary.WorkItems.WorkItem.with_member?/1`), so no machine takes it: `name` is the
  #     member's name as the pages show it (`Apiary.Accounts.User.short_name/1`);
  #   * `:harness`, its harness walk is not resolved yet (`Apiary.Harnesses.WalkJob`);
  #   * `:no_pool`, no pool that serves the workspace's runs is ready
  #     (`c:Apiary.Edition.machines_ready/1`);
  #   * `{:no_fit, key, pool}`, no such pool can start its machine type of key `key`
  #     (`Apiary.MachineTypes.unserved/2`): `pool` is the name of the first of them, or
  #     `:instance` for the instance's pool, a pool of no organisation and no workspace,
  #     whose admins are the instance's;
  #   * `{:variables, target, names}`, a run that continues a run whose verdict asked a
  #     person to add variables to its target waits until its agent receives each
  #     (`dispatch_runs.waits_for_variables`, `Apiary.Dispatches.release_variables/1`):
  #     `target` is `%{public_id:, system:, path:}`, for its name and the link to its
  #     Secrets and variables tab, and `names` those of them the agent does not receive
  #     yet (`Apiary.Variables.not_for_agent/3`);
  #   * `{:report_wait, until}`, a run that continues a run whose model provider refused
  #     its key (`model_key_switch`) waits until `until` (`dispatch_runs.report_wait_until`)
  #     for that run's report of its keys, while `until` is later than now;
  #   * of the run's model providers (`dispatch_runs.model_provider_ids`), while runs are
  #     given model keys, when no key of any of them can be given
  #     (`Apiary.ModelKeys.waiting_reason/3`), the first that applies:
  #       * `{:refreshing, provider, key}`, a sign-in that expires before the end of the
  #         run's time limit is refreshed in the background, `{:restart, provider, key}`
  #         while the node is stopping and the refresh starts after it starts again;
  #         only a key in the claim's refresh window counts
  #         (`Apiary.ModelKeys.Order.refresh_window/2`);
  #       * `{:cooldown, provider, until}`, every key is in cooldown: `provider` is the
  #         name of the one whose key leaves its cooldown first, nil for a provider of
  #         another organisation than the run's, left from when an operator managed whole
  #         organisations, and `until` when that key leaves it;
  #       * `{:cooldown_or_new_key, provider, until}`, the same where a key also needs a new
  #         value (the next item): `provider` is nil too for a run with the keys of several
  #         providers;
  #       * `{:sign_in, provider, key}`, a sign-in needs a new one, and
  #         `{:new_key, provider, key}`, a provider rejected a key's value: nobody but a
  #         person's new value ends either. `provider` is the provider's public id, `key`
  #         `%{id: row id, identity: name}` of the key, for the link to the key's page and
  #         its name, its label or else its identity line (`Apiary.ModelKeys.Identity`; the
  #         id is nil for a key deleted since the reason was found, and the name is the
  #         provider's name); a provider of
  #         another organisation has none of these two;
  #   * `{:base, title}`, a red base holds it (`Apiary.Facts.Base`): `title` is the title
  #     of the collection of its work item's change request;
  #   * `{:place_run, run}`, another run, of any work item, that is claimed or handed over
  #     holds a place that the run writes, or a waiting run of an earlier process goes
  #     before it there (`Apiary.Dispatches.WritePlace.take/1`): `run` is
  #     that run's registered run, `%{number:, public_id:}`, both nil before its claim
  #     registered it. Its number, unlike its attempt, which starts again at 1 with each
  #     take in, names it apart from the waiting run. It comes after the reasons above,
  #     which still hold the run once that run ends, so that a person can act on them while
  #     it runs; and before the image, which the claim checks after it takes the places
  #     (`pick_run/5`), and which that run may be building;
  #   * `{:image, target, build}`, it is held on a run that builds its target's
  #     environment image for the CPU architecture of its machine
  #     (`Apiary.Environments.held/2`): `build` is `{:running, run}` while such a run is
  #     claimed or handed over, its build not over, `run` its registered
  #     run, `%{number:, public_id:}`, both nil before its claim registered it, nil when
  #     none is live;
  #   * `{:busy, pool, in_use, limit}`, every serving pool runs as many machines as its
  #     limit allows (`Apiary.Nodes.instances_in_use/2`), as the claim counts them: the
  #     first pool, with its numbers; `{:busy, :instance}` for the instance's pool, whose
  #     count covers the runs of other organisations;
  #   * `{:behind, n}`, `n` runs of the workspace were queued before it and wait, not
  #     counting a run that waits for a run that holds its place, or for its base, or
  #     whose work item a member has;
  #   * `{:pool, name}`, none of these: the pool `name` has not taken it yet, "Qory Pool"
  #     for the instance's pool, as `Apiary.Runs.Place` shows it; nil for no pool.

  import Ecto.Query

  alias Apiary.{Environments, ModelKeys, Repo}
  alias Apiary.Accounts.User
  alias Apiary.ModelKeys.Identity
  alias Apiary.Dispatches.RunSettings
  alias Apiary.Adapters.Collection
  alias Apiary.Connections.Connection
  alias Apiary.Dispatches.{DispatchRun, WritePlace}
  alias Apiary.Facts.Base
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{ProviderCredential, Target}
  alias Apiary.Secrets.Value
  alias Apiary.WorkItems.WorkItem

  @typedoc "The member who has a run's work item, by name, and whether that is the reader."
  @type member :: %{name: String.t(), you: boolean}

  @typedoc "Why a queued run waits (the moduledoc)."
  @type reason ::
          {:member, member}
          | :harness
          | :no_pool
          | {:no_fit, String.t(), String.t() | :instance}
          | {:variables, %{public_id: String.t(), system: String.t() | nil, path: String.t()},
             [String.t(), ...]}
          | {:report_wait, DateTime.t()}
          | {:cooldown | :cooldown_or_new_key, String.t() | nil, DateTime.t()}
          | {:refreshing | :restart | :sign_in | :new_key, String.t(),
             %{id: Ecto.UUID.t() | nil, identity: String.t()}}
          | {:base, String.t()}
          | {:place_run, %{number: pos_integer | nil, public_id: String.t() | nil}}
          | {:image, String.t(),
             {:running, %{number: pos_integer | nil, public_id: String.t() | nil}} | nil}
          | {:busy, String.t(), non_neg_integer, pos_integer}
          | {:busy, :instance}
          | {:behind, pos_integer}
          | {:pool, String.t() | nil}

  # The instance's pool's name on the pages (`Apiary.Runs.Place`).
  @instance_pool "Qory Pool"

  @doc false
  # reason/3 is why the run of the queue `queued`, waiting, waits at `now` (the moduledoc),
  # for the person `reader`, nil for none.
  @spec reason(DispatchRun.t(), DateTime.t(), User.t() | nil) :: reason
  def reason(%DispatchRun{} = queued, %DateTime{} = now \\ DateTime.utc_now(), reader \\ nil) do
    workspace = Repo.get!(Workspace, queued.workspace_id)
    pools = Apiary.WorkspaceSetup.serving_pools(workspace)

    cond do
      member = member(queued, reader) ->
        {:member, member}

      Repo.exists?(
        from h in RunHarness, where: h.dispatch_run_id == ^queued.id and h.state != :resolved
      ) ->
        :harness

      is_nil(Apiary.Edition.machines_ready(workspace)) ->
        :no_pool

      key = queued.work_item_id && Apiary.MachineTypes.unserved(workspace, queued.work_item_id) ->
        {:no_fit, key, pools |> List.first() |> pool_place()}

      wait = variables_wait(queued, workspace, queued_target(queued)) ->
        wait

      wait = report_wait(queued, now) ->
        wait

      cooling = cooldown(queued, now) ->
        cooling

      base = Base.holds(queued) ->
        {:base, base}

      active = place_run(queued) ->
        {:place_run, active}

      image = image(queued, pools) ->
        image

      busy = busy(pools, now) ->
        busy

      (n = behind(queued)) > 0 ->
        {:behind, n}

      true ->
        {:pool, pools |> List.first() |> pool_name()}
    end
  end

  @doc false
  # needs_person?/1 is whether a machine starts nothing in the place of `run`, a run of the
  # queue in any state, until a person acts, whoever has its work item: no pool that serves
  # the workspace's runs is ready or fits it, or a model key needs a sign-in or a new
  # value. It reads each as `reason/3` does. A red base is none of them: it holds only a run
  # that an event started.
  @spec needs_person?(DispatchRun.t()) :: boolean
  def needs_person?(%DispatchRun{} = run) do
    workspace = Repo.get!(Workspace, run.workspace_id)

    is_nil(Apiary.Edition.machines_ready(workspace)) or
      is_binary(Apiary.MachineTypes.unserved_run(workspace, run)) or needs_key?(run)
  end

  @doc false
  # needs_key?/1 is the part of `needs_person?/1` about the model keys, for a caller that
  # reads the pools itself: whether one needs a sign-in or a new value before `run` starts.
  @spec needs_key?(DispatchRun.t()) :: boolean
  def needs_key?(%DispatchRun{} = run),
    do: match?({kind, _, _} when kind in [:sign_in, :new_key], cooldown(run, DateTime.utc_now()))

  @doc false
  # starts_all/3 is, for each waiting run of the queue of `ids`, the member who has its work
  # item, or else its wait on variables or on its model keys at `now`, for the rows of a
  # list, which read many runs at once: `{:member, member}`, `{:variables, target, names}` and
  # `{:report_wait, until}` (the moduledoc), else the key reason `reason/3` gives, read once
  # for each organisation and list of model providers among the runs, not once for each
  # run. It reads no time limit, so a sign-in a refresh renews in the background does not
  # count; nor the harness, the pools or the machine type, so the run's page may give
  # another reason. A run with no such wait, and one that no longer waits, is not in the map.
  # `reader` is the person who reads the list, nil for none.
  @spec starts_all([Ecto.UUID.t()], DateTime.t(), User.t() | nil) ::
          %{optional(Ecto.UUID.t()) => reason}
  def starts_all(ids, now \\ DateTime.utc_now(), reader \\ nil)

  def starts_all([], _now, _reader), do: %{}

  def starts_all(ids, %DateTime{} = now, reader) when is_list(ids) do
    queued =
      Repo.all(from d in DispatchRun, where: d.id in ^Enum.uniq(ids) and d.state == :waiting)

    members = members(queued, reader)
    queued = Enum.reject(queued, &is_map_key(members, &1.id))
    {variables, queued} = Enum.split_with(queued, &match?([_ | _], &1.waits_for_variables))
    {waits, rest} = Enum.split_with(queued, &report_wait(&1, now))
    keyed = if ProviderCredential.applies?(), do: rest, else: []

    keys =
      keyed
      |> Enum.filter(&match?([_ | _], &1.model_provider_ids))
      |> Enum.group_by(&{&1.organisation_id, &1.model_provider_ids})
      |> Enum.flat_map(fn {{organisation_id, provider_ids}, runs} ->
        reason =
          ModelKeys.waiting_reason(provider_ids, now,
            decrypt: false,
            organisation_id: organisation_id
          )

        shown = reason && words(reason, hd(runs))
        if shown, do: Enum.map(runs, &{&1.id, shown}), else: []
      end)

    waits
    |> Map.new(&{&1.id, report_wait(&1, now)})
    |> Map.merge(Map.new(keys))
    |> Map.merge(variables_waits(variables))
    |> Map.merge(Map.new(members, fn {id, member} -> {id, {:member, member}} end))
  end

  @doc false
  # member/2 is the member who has the work item of `queued`, a waiting run of the queue,
  # as the pages show them to `reader`; nil for none.
  @spec member(DispatchRun.t(), User.t() | nil) :: member | nil
  def member(%DispatchRun{} = queued, reader), do: members([queued], reader)[queued.id]

  # The member who has the work item of each run of `queued`, by the run's id; a run whose
  # work item no member has is not in the map.
  defp members(queued, reader) do
    work_item_ids = for %{work_item_id: id} when is_binary(id) <- queued, uniq: true, do: id

    members =
      from(w in WorkItem.with_member(),
        join: u in assoc(w, :member),
        where: w.id in ^work_item_ids and not is_nil(u.email),
        select: {w.id, u.id, u.email}
      )
      |> Repo.all()
      |> Map.new(fn {id, user_id, email} ->
        {id, %{name: User.short_name(email), you: reader != nil and reader.id == user_id}}
      end)

    for run <- queued, member = members[run.work_item_id], into: %{}, do: {run.id, member}
  end

  # The wait of each run of `queued` that waits for variables, as `variables_wait/3`
  # gives it, read once for each workspace and target among them.
  defp variables_waits(queued) do
    queued
    |> Enum.group_by(&{&1.workspace_id, &1.target_id})
    |> Enum.flat_map(fn {{workspace_id, target_id}, runs} ->
      workspace = Repo.get!(Workspace, workspace_id)

      with %Target{} = target <- target_id && Repo.get(Target, target_id),
           names = runs |> Enum.flat_map(& &1.waits_for_variables) |> Enum.uniq(),
           [_ | _] = missing <- Apiary.Variables.not_for_agent(workspace, target, names) do
        shown = Map.take(target, [:public_id, :system, :path])

        for run <- runs,
            [_ | _] = left <- [Enum.filter(run.waits_for_variables, &(&1 in missing))],
            do: {run.id, {:variables, shown, left}}
      else
        _none -> []
      end
    end)
    |> Map.new()
  end

  # A run that waits for variables (the moduledoc): the names of them that its agent does
  # not receive yet (`Apiary.Variables.not_for_agent/3`); nil for any other run, and for
  # one that receives them all, which a write of the variables lets go
  # (`Apiary.Dispatches.release_variables/1`).
  defp variables_wait(
         %DispatchRun{waits_for_variables: [_ | _] = names},
         %Workspace{} = workspace,
         %Target{} = target
       ) do
    case Apiary.Variables.not_for_agent(workspace, target, names) do
      [_ | _] = missing -> {:variables, Map.take(target, [:public_id, :system, :path]), missing}
      [] -> nil
    end
  end

  defp variables_wait(_queued, _workspace, _target), do: nil

  defp queued_target(%DispatchRun{waits_for_variables: [_ | _], target_id: id})
       when is_binary(id),
       do: Repo.get(Target, id)

  defp queued_target(_queued), do: nil

  # A run that continues a run whose model provider refused its key waits for that run's
  # report until `report_wait_until` (the moduledoc).
  defp report_wait(%DispatchRun{report_wait_until: %DateTime{} = until}, now),
    do: if(DateTime.after?(until, now), do: {:report_wait, until})

  defp report_wait(_queued, _now), do: nil

  # No key of the run's model providers can be given at `now`: why (the moduledoc).
  defp cooldown(%DispatchRun{model_provider_ids: [_ | _] = ids} = queued, now) do
    with true <- ProviderCredential.applies?(),
         horizon = RunSettings.horizon_for(queued, now),
         reason when not is_nil(reason) <-
           ModelKeys.waiting_reason(ids, now,
             expires_before: horizon,
             decrypt: false,
             organisation_id: queued.organisation_id
           ) do
      words(reason, queued)
    else
      _not_waiting -> nil
    end
  end

  defp cooldown(_queued, _now), do: nil

  # No name for a provider of another organisation than the run's, left from when an
  # operator managed whole organisations: the run's organisation's people do not read it.
  defp words({kind, %Connection{} = provider, until}, queued)
       when kind in [:cooldown, :cooldown_or_new_key] do
    name = if provider.organisation_id == queued.organisation_id, do: provider.name
    {kind, name, until}
  end

  defp words({:cooldown_or_new_key, nil, until}, _queued), do: {:cooldown_or_new_key, nil, until}

  # A reason about a key has the key's row id, for the link to its page, and its name, its
  # label or else its identity line (`Apiary.ModelKeys.Identity.ref/2`). For a key deleted
  # since the reason was found, the run keeps the reason: the row id is nil, and the name
  # is the provider's name.
  defp words({kind, %Connection{} = provider, value_id}, queued) do
    if provider.organisation_id == queued.organisation_id do
      {row_id, identity} = Identity.ref(provider, value_id) || {nil, provider.name}
      {kind, provider.public_id, %{id: row_id, identity: identity}}
    end
  end

  @doc false
  # key_names/2 is the names of the model keys of the registered run `run_id`, in the
  # keys' order, each once, for a text that is stored and that agents read: a key's label,
  # else its provider's name, never its identity line, which can have an email or the end
  # of a value. A key of a provider of another organisation than `organisation_id`, the
  # run's, or of a provider deleted since, has no name here.
  @spec key_names(Ecto.UUID.t(), Ecto.UUID.t()) :: [String.t()]
  def key_names(run_id, organisation_id) do
    rows = ProviderCredential.rows(%{id: run_id})
    ids = rows |> Enum.map(& &1.connection_id) |> Enum.reject(&is_nil/1)

    providers =
      from(c in Connection, where: c.id in ^ids and c.organisation_id == ^organisation_id)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    value_ids = rows |> Enum.map(& &1.secret_value_id) |> Enum.reject(&is_nil/1)

    labels =
      from(v in Value, where: v.id in ^value_ids, select: {v.id, v.label})
      |> Repo.all()
      |> Map.new()

    for row <- rows, provider = providers[row.connection_id], uniq: true do
      Identity.display_name(labels[row.secret_value_id], provider.name)
    end
  end

  # The registered run of the run that holds a place that the run writes, as the claim
  # reads it (`Apiary.Dispatches.WritePlace.take/1`): its number and public id, both nil
  # before its claim registered it.
  defp place_run(%DispatchRun{} = queued) do
    case holder(queued) do
      nil ->
        nil

      %DispatchRun{id: id} ->
        Repo.one(
          from r in DispatchRun,
            left_join: g in subquery(Apiary.Runs.Run.registered()),
            on: g.dispatch_run_id == r.id,
            where: r.id == ^id,
            select: %{number: g.number, public_id: g.public_id}
        )
    end
  end

  # The run that holds a place that the run of the queue writes, else the waiting run that
  # goes before it there (`Apiary.Dispatches.WritePlace.ahead/3`, with `order` read once
  # for many runs); nil for none.
  defp holder(%DispatchRun{} = queued, order \\ :read) do
    places = WritePlace.of_run(queued)

    WritePlace.holder(queued.organisation_id, places, queued.id) ||
      if(places != [], do: WritePlace.ahead(queued, places, order))
  end

  # Held on a run that builds its target's environment image for the CPU architecture of
  # its machine, with the default machine type read now
  # (`Apiary.Dispatches.DispatchRun.arch/2`), with the newest such run of that target,
  # claimed or handed over with its build not over, and its registered run, as
  # `Apiary.Environments.held/2` reads it under that build's prebuild image: an image
  # built under another one does not serve the run while that build runs.
  defp image(%DispatchRun{work_item_id: nil}, _pools), do: nil
  defp image(_queued, []), do: nil

  defp image(%DispatchRun{} = queued, _pools) do
    default = Apiary.MachineTypes.default_type()

    with true <- Environments.holds?(queued.workspace_id),
         %Target{} = target <- Repo.get(Target, queued.target_id),
         %{prebuild_image: prebuild_image} = building <-
           build(queued, target, DispatchRun.arch(queued, default)),
         true <-
           Repo.exists?(
             from r in DispatchRun,
               as: :run,
               where: r.id == ^queued.id,
               where:
                 exists(
                   Environments.held(
                     DispatchRun.arch(%{machine_spec: nil}, default),
                     prebuild_image
                   )
                 )
           ) do
      {:image, target.path, {:running, Map.delete(building, :prebuild_image)}}
    else
      _not_held -> nil
    end
  end

  defp build(queued, target, arch) do
    Repo.one(
      from r in DispatchRun,
        join: c in Collection,
        on: c.id == r.source_collection_id,
        left_join: g in subquery(Apiary.Runs.Run.registered()),
        on: g.dispatch_run_id == r.id,
        where: r.workspace_id == ^queued.workspace_id and r.step != ^DispatchRun.prebuild(),
        where: fragment("? IS NOT DISTINCT FROM ?", r.environment_arch, type(^arch, :string)),
        where: r.state in [:claimed, :handed_over],
        where: is_nil(r.build_over_at) and r.environment_ref == c.environment_ref,
        where: c.target_system == ^target.system and c.target_path == ^target.path,
        order_by: [desc: r.environment_ref_at, desc: r.id],
        limit: 1,
        select: %{
          number: g.number,
          public_id: g.public_id,
          prebuild_image: r.environment_prebuild_image
        }
    )
  end

  # Every serving pool at its limit, counted as the claim counts it; the first, with its
  # numbers.
  defp busy([], _now), do: nil

  defp busy(pools, now) do
    counts =
      for pool <- pools,
          do: {pool, pool.instance_limit && Apiary.Nodes.instances_in_use(pool, now)}

    if Enum.all?(counts, fn {pool, in_use} ->
         pool.instance_limit && in_use >= pool.instance_limit
       end) do
      case hd(counts) do
        {%Node{workspace_id: nil}, _in_use} -> {:busy, :instance}
        {pool, in_use} -> {:busy, pool.name, in_use, pool.instance_limit}
      end
    end
  end

  # A run that waits for a run that holds its place (`{:place_run, run}`), that a red
  # base holds (`{:base, title}`), that waits for variables, or whose work item a member
  # has, is not counted: the claim passes it (`Apiary.Dispatches.waiting_query/5`).
  defp behind(queued) do
    order = WritePlace.order(queued.workspace_id)

    from(r in DispatchRun,
      as: :run,
      where: r.workspace_id == ^queued.workspace_id and r.state == :waiting,
      where: ^Base.not_held(),
      where: is_nil(r.waits_for_variables),
      where:
        not exists(from w in WorkItem.with_member(), where: w.id == parent_as(:run).work_item_id),
      where:
        r.queued_at < ^queued.queued_at or
          (r.queued_at == ^queued.queued_at and r.id < ^queued.id)
    )
    |> Repo.all()
    |> Enum.count(&is_nil(holder(&1, order)))
  end

  # The first serving pool of a run that no pool fits: `:instance` for the instance's
  # pool, by its place, not its name, which a workspace's pool can have too.
  defp pool_place(%Node{organisation_id: nil, workspace_id: nil}), do: :instance
  defp pool_place(pool), do: pool_name(pool)

  defp pool_name(nil), do: nil
  defp pool_name(%Node{organisation_id: nil, workspace_id: nil}), do: @instance_pool
  defp pool_name(%Node{name: name}), do: name
end

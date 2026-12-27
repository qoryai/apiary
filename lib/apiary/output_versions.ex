defmodule Apiary.OutputVersions do
  # The delivered versions of a work item, one row for each version of a delivered type that
  # a run stored, as the output frame of a stage's tab and the output block of a run's page
  # show them. Left out of the documentation at `/docs` (`@moduledoc false`), as the work
  # items are.
  #
  # A delivered type is an entry of the harness record that has `deliver`
  # (`Apiary.Processes.delivered_entries/1`). qory names each delivered version after its
  # target, so a type has one artifact for each target (`Apiary.Artifacts.Delivery`): every
  # artifact of the type is read, and the Builds on line of a row looks only within its own
  # artifact.
  #
  # `Apiary.Outputs` reads one stored version by its type's schema. This module reads the
  # database around it: which versions count, the schema of a version's run, when a run
  # ended, whether an approval covers a version, the integration of a delivery, and the head
  # and plan texts that the Commits entry needs.
  #
  # `list_cached/5` and `for_run/4` take and return a cache, a map the caller keeps between
  # reads: a stored version never changes, so what was read of it (its stored file and
  # schema, the text of a plan, whether its run's review failed) is kept by its public
  # id, and each call returns the entries it used, so the cache does not grow. The delivery of
  # a version, the approvals, the links and the rows' order are read each time: they change.
  @moduledoc false

  import Ecto.Query

  alias Apiary.{Artifacts, Outputs, Processes, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Collection
  alias Apiary.Artifacts.Type
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Integrations.Links
  alias Apiary.Nodes.Node
  alias Apiary.Runs.{Preparation, PushedCommit, Run, Target}
  alias Apiary.Stages.Artifacts, as: StageArtifacts
  alias Apiary.Stages.{GateDecision, Withdrawals}
  alias Apiary.WorkItems.WorkItem

  # The versions read for one artifact, newest first. The Builds on line of a row looks for
  # the head of an earlier row among these.
  @max_versions 50
  # The most of a stored version and of a plan that is read.
  @max_json_bytes 1_048_576
  @max_plan_bytes 262_144
  @max_plan_rows 200
  @max_text 200
  @stage_reasons [:invalid, :unreachable, :not_permitted]
  # The member that the contract keeps fixed: no screen shows it.
  @hidden "draft"

  @id ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/

  @doc """
  The delivered types of `work_item`: the names of the entries of its process version's
  harness record that have `deliver` (`Apiary.Processes.delivered_entries/1`), in the order
  of the record. The answer is kept in `cache` by the id of the work item's process version
  (`Apiary.Processes.version_for/1`), so a page that draws again reads the record once.
  `{types, cache}`.
  """
  @spec types_cached(WorkItem.t(), map) :: {[String.t()], map}
  def types_cached(%WorkItem{} = work_item, cache) do
    %{id: id} = version = Processes.version_for(work_item)

    case Map.fetch(cache, {:types, id}) do
      {:ok, types} ->
        {types, cache}

      :error ->
        types = version |> Processes.harness_template() |> type_names()
        {types, Map.put(cache, {:types, id}, types)}
    end
  end

  defp type_names(record),
    do: for(%{"name" => name} <- Processes.delivered_entries(record), do: name)

  @doc """
  Whether the work item's harness is the Qory harness: its process version's harness
  template was saved as the Qory harness (`source` "qory") or read from its address
  (`Apiary.Harnesses.Qory.git/0`), as `Apiary.MachineTypes` tells a file of the Qory harness.
  False for no template.
  """
  @spec qory_harness?(WorkItem.t()) :: boolean
  def qory_harness?(%WorkItem{} = work_item) do
    case work_item |> Processes.version_for() |> Processes.harness_template() do
      %{} = template ->
        template["source"] == "qory" or template["git"] == Apiary.Harnesses.Qory.git()

      nil ->
        false
    end
  end

  @doc """
  The rows of the work item's versions of `type`, in every artifact of the type, newest
  first, from `artifacts` (`Apiary.Artifacts.list/1`). A version a cancelled run wrote, a
  withdrawal and a version with no schema are left out. `[]` for none. With `only`, a list
  of version public ids, the rows of those versions alone.

  Without `only`, a run that stored several versions of one artifact has one row there, its
  last version's. An earlier version of the run has a row too where it is approved and the
  last one is not, or where it has a delivery and the last one has none. A version that no
  run wrote always has its row.

  A row is `%{id:, number:, type:, run:, attempt:, run_id:, workspace_id:, stage_id:, at:,
  approved:, rows:, target:, delivery:, delivery_adapter_id:, system:, unsent:}`: the
  version's public id and number, its type, its run's number, its attempt in the take in
  (`Apiary.Dispatches.DispatchRun`, nil where no run wrote it), the run's public id and
  workspace (nil where no run is registered), the stage it was made in, when its run ended
  (when it was stored, for a run that has not ended), whether an approval that counts
  covers it (`Apiary.Stages.Withdrawals`), the entries of `Apiary.Outputs.read/2`, where
  each commit and each reference has `link`, the address of its page (`linked/2`), its
  destination, where its delivery stands (`delivery/3`), the adapter it was sent to, and
  the system of its target. `unsent` is true for a version that has no delivery and whose
  run's newest verdict did not pass.
  """
  @spec list(WorkItem.t(), String.t() | nil, [Artifacts.Artifact.t()], [String.t()] | nil) ::
          [map]
  def list(work_item, type, artifacts, only \\ nil),
    do: work_item |> list_cached(type, artifacts, only, %{}) |> elem(0)

  @doc """
  `list/4` with a cache: `{rows, cache}`. A version's stored file is read once and a plan's
  file once, whatever number of rows use them; the versions that only an earlier row's
  Builds on line would need are read only when a wanted row of the same artifact has a
  base. Rows of different artifacts are ordered by when the version was stored.
  """
  @spec list_cached(
          WorkItem.t(),
          String.t() | nil,
          [Artifacts.Artifact.t()],
          [String.t()] | nil,
          map
        ) :: {[map], map}
  def list_cached(work_item, type, artifacts, only, cache)

  def list_cached(%WorkItem{} = work_item, type, artifacts, only, cache) when is_binary(type) do
    # Each artifact of the type: all its versions, and those that count, newest first.
    lists =
      for %{type: ^type, versions: all} <- artifacts,
          listed = all |> counted() |> within(only),
          listed != [],
          do: {all, listed}

    everything = Enum.flat_map(lists, &elem(&1, 1))
    included = MapSet.new(everything, & &1.public_id)
    ends = run_ends(everything)
    approved = approved(work_item, everything)
    verdicts = verdict_versions(artifacts)

    {reads, state} =
      Enum.flat_map_reduce(lists, {cache, %{}}, fn {_all, listed}, state ->
        reads_of(listed, type, only, state)
      end)

    reads = Map.new(reads)

    # The plans are read only for the versions with a `deliverable:` step to word.
    texted = Enum.filter(everything, &changes?(Map.get(reads, &1.public_id)))
    plan_types = plan_types(texted)
    plans = plans(artifacts, Map.values(plan_types))
    pushed = pushed_bases(work_item, Map.values(reads))

    {rows, state} =
      Enum.flat_map_reduce(lists, state, fn {all, listed}, state ->
        {rows, _heads, state} =
          listed
          |> Enum.reverse()
          |> Enum.reduce({[], [], state}, fn version, {rows, heads, state} ->
            read = Map.get(reads, version.public_id)

            if is_nil(read) do
              {rows, heads, state}
            else
              hidden? = hidden_before?(all, version, included) or pushed?(read, pushed)

              {read, state} =
                with_texts(read, plans[plan_types[version.run_id]], version, state)

              read = based(read, version.run_id, heads, hidden?)
              run = version.run && version.run.run
              delivery = delivery(version, read.schema, read.content)

              {unsent, state} =
                if is_nil(delivery),
                  do: review_failed?(verdicts, version.run_id, state),
                  else: {false, state}

              row = %{
                id: version.public_id,
                number: version.number,
                type: type,
                run: run && run.number,
                attempt: version.run && version.run.attempt,
                run_id: run && run.public_id,
                workspace_id: version.workspace_id,
                stage_id: version.stage_id,
                at: Map.get(ends, run && run.public_id) || version.inserted_at,
                approved: MapSet.member?(approved, version.public_id),
                rows: read.rows,
                target: read.target,
                delivery: delivery,
                delivery_adapter_id: version.delivery_adapter_id,
                system: read.system,
                unsent: unsent
              }

              {[{version, row} | rows], heads(row, version.run_id) ++ heads, state}
            end
          end)

        {if(is_nil(only), do: last_of_runs(rows), else: rows), state}
      end)

    {old, new} = state
    kept = Map.filter(old, fn {{kind, _id}, _value} -> kind == :types end)

    rows =
      for {_version, row} <- Enum.sort_by(rows, &elem(&1, 0).inserted_at, {:desc, DateTime}),
          is_nil(only) or row.id in only,
          do: row

    {linked(rows, everything), Map.merge(kept, new)}
  end

  def list_cached(_work_item, _type, _artifacts, _only, cache), do: {[], cache}

  # The rows of one artifact, `{version, row}` newest first, with one for each run (`list/4`).
  defp last_of_runs(rows) do
    last = rows |> Enum.reverse() |> Map.new(fn {version, row} -> {version.run_id, row} end)

    Enum.filter(rows, fn {%{run_id: run_id}, row} ->
      last = last[run_id]

      is_nil(run_id) or row.id == last.id or (row.approved and not last.approved) or
        (not is_nil(row.delivery) and is_nil(last.delivery))
    end)
  end

  # `{[{id, read}], state}` for the versions of one artifact that are read: those asked for,
  # and the others only when one asked for has a base.
  defp reads_of(listed, type, only, state) do
    {wanted, others} =
      listed |> Enum.reverse() |> Enum.split_with(&(is_nil(only) or &1.public_id in only))

    {wanted_reads, state} = read_all(wanted, type, state)
    needs_others? = Enum.any?(wanted_reads, fn {_id, read} -> based?(read) end)
    {other_reads, state} = if needs_others?, do: read_all(others, type, state), else: {[], state}
    {wanted_reads ++ other_reads, state}
  end

  @doc """
  What a run's page shows of its delivered versions, with the cache of `list_cached/5`:
  `{shown, cache}`, `shown` a list with one `%{type:, rows:, names:, titles:, stage_names:,
  qory:}`
  for each delivered type of the run's harness record (`Apiary.Processes.run_record/1`)
  that the run stored a version of, in the order of the record: the type's name, the rows
  (`list/4`) of the versions of that type the run stored, by the version's public id, the
  integration name for each delivery (`names/2`), the first column title of each Applied
  table (`applied_titles/1`), the stage names by id and whether the
  work item's harness is the Qory harness (`qory_harness?/1`, read only where a row failed
  as `invalid`). `[]` for a run no queue started, a run that stored no version of a
  delivered type, and a reader of another workspace. `outputs` is the versions the run
  pushed (`Apiary.Runs.Preparation`'s `outputs`).
  """
  @spec for_run(Scope.t(), Run.t(), [map], map) ::
          {[
             %{
               type: String.t(),
               rows: %{String.t() => map},
               names: map,
               titles: map,
               stage_names: map,
               qory: boolean
             }
           ], map}
  def for_run(%Scope{} = scope, %Run{dispatch_run_id: id} = run, [_ | _] = outputs, cache)
      when is_binary(id) do
    {types, cache} = run_types(id, cache)

    stored =
      for type <- types,
          ids = for(%{type: ^type, public_id: public_id} <- outputs, do: public_id),
          ids != [],
          do: {type, ids}

    with [_ | _] <- stored,
         %WorkItem{} = work_item <- Preparation.work_item(scope, run) do
      artifacts = Artifacts.list(work_item)

      # Each type reads from the cache it was given, and the cache returned keeps what any
      # of them used.
      {shown, reads} =
        Enum.flat_map_reduce(stored, %{}, fn {type, ids}, reads ->
          {rows, used} = list_cached(work_item, type, artifacts, ids, cache)
          {shown(work_item, type, rows), Map.merge(reads, used)}
        end)

      {shown, reads}
    else
      _none -> {[], cache}
    end
  end

  def for_run(_scope, _run, _outputs, cache), do: {[], cache}

  defp shown(_work_item, _type, []), do: []

  defp shown(work_item, type, rows) do
    [
      %{
        type: type,
        rows: Map.new(rows, &{&1.id, &1}),
        names: names(work_item, rows),
        titles: applied_titles(rows),
        stage_names: stage_names(work_item, rows),
        qory:
          Enum.any?(rows, &match?(%{delivery: {:failed, :invalid, _}}, &1)) and
            qory_harness?(work_item)
      }
    ]
  end

  # The stage names of the work item's process version, by stage id, read only for a row
  # whose delivery failed with `invalid`, `unreachable` or `not_permitted`: its sentence names
  # the stage to run again.
  defp stage_names(work_item, rows) do
    if Enum.any?(
         rows,
         &match?(%{delivery: {:failed, reason, _}} when reason in @stage_reasons, &1)
       ) do
      for %{"id" => id, "name" => name} <- Processes.stages(Processes.version_for(work_item)),
          into: %{},
          do: {id, name}
    else
      %{}
    end
  end

  # The delivered types of the run of the queue `id`, from the record of its harness commit
  # (`Apiary.Processes.run_record/1`), kept in the cache: a run's record does not change.
  defp run_types(id, cache) do
    case Map.fetch(cache, {:types, id}) do
      {:ok, types} ->
        {types, cache}

      :error ->
        types =
          case Repo.get(DispatchRun, id) do
            %DispatchRun{} = dispatch_run ->
              dispatch_run |> Processes.run_record() |> type_names()

            nil ->
              []
          end

        {types, Map.put(cache, {:types, id}, types)}
    end
  end

  @doc """
  The name of the integration for each delivery of `rows`, by the row's public id: the
  adapter the version was sent to (`delivery_adapter_id`), else the adapter that draws the
  system of the version's target in the workspace's collections (`system_names/2`). A row
  with no delivery, or with no such adapter, is not in the map.
  """
  @spec names(WorkItem.t(), [map]) :: %{String.t() => String.t()}
  def names(%WorkItem{} = work_item, rows) do
    delivered = Enum.filter(rows, & &1.delivery)
    ids = for %{delivery_adapter_id: id} <- delivered, is_binary(id), uniq: true, do: id

    adapters =
      if ids == [],
        do: %{},
        else:
          Repo.all(from a in Node, where: a.id in ^ids, select: {a.id, coalesce(a.title, a.name)})
          |> Map.new()

    systems = for row <- delivered, is_nil(row.delivery_adapter_id), uniq: true, do: row.system
    by_system = system_names(work_item, Enum.reject(systems, &is_nil/1))

    for row <- delivered,
        name = adapters[row.delivery_adapter_id] || by_system[row.system],
        into: %{},
        do: {row.id, name}
  end

  @doc """
  The title of the first column of the Applied table of each row of `rows` that lists what
  its adapter applied, by the row's public id: the title that the adapter the version was
  sent to declares for the row's type, its kind of change request (`applied_titles` of
  `Apiary.Nodes.Node`). A row whose adapter declares none is not in the map.
  """
  @spec applied_titles([map]) :: %{String.t() => String.t()}
  def applied_titles(rows) do
    applied =
      for %{delivery: {:delivered, %{applied: [_ | _]}}, delivery_adapter_id: id} = row <- rows,
          is_binary(id),
          do: row

    ids = applied |> Enum.map(& &1.delivery_adapter_id) |> Enum.uniq()

    titles =
      if ids == [],
        do: %{},
        else:
          Repo.all(from a in Node, where: a.id in ^ids, select: {a.id, a.applied_titles})
          |> Map.new()

    for row <- applied,
        %{} = by_kind <- [titles[row.delivery_adapter_id]],
        title = by_kind[row.type],
        is_binary(title),
        into: %{},
        do: {row.id, title}
  end

  @doc """
  The name of the integration that draws each of `systems` (`target_system` of the
  workspace's collections), by system. A system that no collection of the workspace names
  is not in the map.
  """
  @spec system_names(WorkItem.t(), [String.t()]) :: %{String.t() => String.t()}
  def system_names(_work_item, []), do: %{}

  def system_names(%WorkItem{workspace_id: workspace_id}, systems) do
    Repo.all(
      from c in Collection,
        join: a in Node,
        on: a.id == c.adapter_id,
        where: c.workspace_id == ^workspace_id and c.target_system in ^systems,
        order_by: [asc: c.inserted_at, asc: c.id],
        select: {c.target_system, coalesce(a.title, a.name)}
    )
    |> Enum.reverse()
    |> Map.new()
  end

  @doc """
  The destination of `version`, a stored version, and its schema, for the line of the gate
  card, from its stored `content` (`Apiary.Outputs.destination_label/1`), where its
  delivery stands, as `delivery` and as `standing` (`Apiary.Artifacts.Delivery.standing/2`,
  now), and its `title` and `url` as `change/3` has them:
  `%{target:, delivery:, standing:, title:, url:}`. Pure but for the schema, which is read
  from the record of the version's run (`Apiary.Processes.run_record/1`).
  """
  @spec gate_line(map, String.t(), map | nil) :: %{
          target: String.t() | nil,
          delivery: term,
          standing: :trying | :not_delivered | nil,
          title: String.t() | nil,
          url: String.t() | nil
        }
  def gate_line(version, type, content) do
    content = content || %{}
    schema = shown_schema(version, type)

    Map.merge(
      %{
        target: Outputs.destination_label(content),
        delivery: delivery(version, schema, content),
        standing: Apiary.Artifacts.Delivery.standing(version, DateTime.utc_now())
      },
      Map.take(change_of(version, schema, content), [:title, :url])
    )
  end

  @doc """
  The change that `version`, a stored version of a delivered type `type`, makes, as its
  pages show it, from its stored `content`: `%{title:, text:, url:}`. `title` and `text`
  are the values of its first members with the primitives `title` and `text`
  (`Apiary.Outputs.read/2`), nil for none or a blank title. `url` is the address of the
  change that the adapter's reply gave (`delivery_reply`, `Apiary.Artifacts.Delivery`),
  nil until a reply has one. Pure but for the schema, as `gate_line/3`.
  """
  @spec change(map, String.t(), map | nil) :: %{
          title: String.t() | nil,
          text: String.t() | nil,
          url: String.t() | nil
        }
  def change(version, type, content),
    do: change_of(version, shown_schema(version, type), content || %{})

  defp change_of(version, schema, content) do
    %{rows: rows} = Outputs.read(schema, content)

    %{
      title: rows |> text(:title) |> Apiary.ExternalText.present(),
      text: text(rows, :text),
      url: address_url(Map.get(version, :delivery_reply))
    }
  end

  defp shown_schema(version, type) do
    case without_hidden(schema_of(version, type)) do
      {:ok, schema} -> schema
      :none -> %{}
    end
  end

  # The value of the first row with `primitive`, where it is a text.
  defp text(rows, primitive) do
    case Outputs.first_row(rows, primitive) do
      %{value: value} when is_binary(value) -> value
      _none -> nil
    end
  end

  defp address_url(%{"address" => %{"url" => url}}) when is_binary(url), do: url
  defp address_url(_reply), do: nil

  # `Apiary.Outputs.delivery/3`. A version that failed as `invalid` on the title and has no
  # member with the primitive `title` has `title_pointer`: the entry's title is the ticket's.
  # One that failed as `unreachable` or `not_permitted` has `resending`, whether it is to
  # be sent again (`Apiary.Artifacts.Delivery.resend_due?/2`).
  defp delivery(version, schema, content) do
    case Outputs.delivery(version, schema, content) do
      {:failed, :invalid, %{member: nil} = failure} ->
        {:failed, :invalid,
         Map.put(failure, :title_pointer, title_pointer?(version.delivery_detail))}

      {:failed, reason, failure} when reason in [:unreachable, :not_permitted] ->
        resending = Apiary.Artifacts.Delivery.resend_due?(version, DateTime.utc_now())
        {:failed, reason, Map.put(failure, :resending, resending)}

      delivery ->
        delivery
    end
  end

  defp title_pointer?("#/title" <> _rest), do: true
  defp title_pointer?(_pointer), do: false

  ## The versions

  # The versions that count: no cancelled run's, no withdrawal. Newest first.
  defp counted(versions),
    do: Enum.reject(versions, &(&1.withdrawn or Artifacts.cancelled?(&1)))

  # Up to `@max_versions` of one artifact, from the newest of `only` for a read of some
  # versions.
  defp within(versions, nil), do: Enum.take(versions, @max_versions)

  defp within(versions, only) do
    case Enum.find(versions, &(&1.public_id in only)) do
      nil ->
        []

      newest ->
        versions |> Enum.drop_while(&(&1.number > newest.number)) |> Enum.take(@max_versions)
    end
  end

  # Whether a version older than `version` is not among the rows: beyond the window, or
  # one that does not count (`Artifacts.cancelled?/1`). Its head may be the base.
  defp hidden_before?(all, version, included) do
    Enum.any?(all, fn other ->
      other.number < version.number and not other.withdrawn and
        not MapSet.member?(included, other.public_id)
    end)
  end

  # The bases of `reads` that a run of the work item reported it pushed
  # (`Apiary.Runs.PushedCommit`).
  defp pushed_bases(%WorkItem{id: id}, reads) do
    case for %{commits: %{base: %{commit: base}}} <- reads, uniq: true, do: base do
      [] ->
        MapSet.new()

      bases ->
        Repo.all(
          from c in PushedCommit,
            join: r in Run,
            on: r.id == c.run_id,
            join: d in DispatchRun,
            on: d.id == r.dispatch_run_id,
            where: d.work_item_id == ^id and c.commit in ^bases,
            select: c.commit
        )
        |> MapSet.new()
    end
  end

  defp pushed?(%{commits: %{base: %{commit: base}}}, pushed), do: base in pushed
  defp pushed?(_read, _pushed), do: false

  # When each run ended, by the run's public id.
  defp run_ends(versions) do
    ids = for %{run: %{run: %Run{public_id: id}}} <- versions, is_binary(id), do: id

    if ids == [] do
      %{}
    else
      Repo.all(
        from r in Run.registered(),
          where: r.public_id in ^ids and not is_nil(r.exited_at),
          select: {r.public_id, r.exited_at}
      )
      |> Map.new()
    end
  end

  # The public ids of the versions that an approval that counts covers
  # (`Apiary.Stages.Withdrawals`).
  defp approved(%WorkItem{id: id} = work_item, versions) do
    ids = Enum.map(versions, & &1.public_id)

    from(d in GateDecision,
      as: :decision,
      where: d.work_item_id == ^id and d.kind == :approve,
      select: d.versions
    )
    |> Withdrawals.counted(work_item)
    |> Repo.all()
    |> List.flatten()
    |> Enum.filter(&(&1 in ids))
    |> MapSet.new()
  end

  # The newest version of the verdict of each run that stored one, by the run's id (`run_id`).
  defp verdict_versions(artifacts) do
    for %{type: "verdict", name: "main", versions: versions} <- artifacts,
        version <- Enum.reverse(versions),
        is_binary(version.run_id),
        not version.withdrawn,
        into: %{},
        do: {version.run_id, version}
  end

  # `{failed, state}`: whether the run's newest verdict is not `passed`, its review did not
  # pass. A run with no verdict, or one that cannot be read, has not failed. The answer is
  # kept by the verdict version's public id.
  defp review_failed?(verdicts, run_id, state) do
    case verdicts[run_id] do
      nil ->
        {false, state}

      version ->
        fetch(state, {:verdict, version.public_id}, fn ->
          match?(
            %{"verdict" => verdict} when verdict != "passed",
            StageArtifacts.read_json(version)
          )
        end)
    end
  end

  ## The cache

  # fetch/3 is the value of `key` in the cache of the caller, else in what this call read,
  # else `fun.()`; the value is kept in what this call returns.
  defp fetch({old, new}, key, fun) do
    cond do
      Map.has_key?(new, key) ->
        {Map.fetch!(new, key), {old, new}}

      Map.has_key?(old, key) ->
        value = Map.fetch!(old, key)
        {value, {old, Map.put(new, key, value)}}

      true ->
        value = fun.()
        {value, {old, Map.put(new, key, value)}}
    end
  end

  ## The stored files

  # `{[{id, read}], state}` for each version with a schema, `read` as `read_version/2` has it.
  defp read_all(versions, type, state) do
    {reads, state} =
      Enum.map_reduce(versions, state, fn version, state ->
        {read, state} =
          fetch(state, {:version, version.public_id}, fn -> read_version(version, type) end)

        {{version.public_id, read}, state}
      end)

    {Enum.reject(reads, fn {_id, read} -> is_nil(read) end), state}
  end

  defp based?(%{commits: %{base: base}}), do: not is_nil(base)
  defp based?(_read), do: false

  # `%{schema:, content:, rows:, target:, system:, commits:}`, nil for a version with no
  # schema. A stored file of a size the type allows is decoded; a larger one, or one that
  # cannot be read, gives no rows.
  defp read_version(version, type) do
    with {:ok, schema} <- without_hidden(schema_of(version, type)) do
      content = read_content(version)
      %{rows: rows, target: target} = Outputs.read(schema, content)

      %{
        schema: schema,
        content: content,
        rows: rows,
        target: target,
        system: target_system(content),
        commits: Enum.find_value(rows, &(&1.primitive == :commits && &1.value))
      }
    else
      :none -> nil
    end
  end

  defp read_content(%{files: [%{size: size} | _rest]} = version) when size <= @max_json_bytes,
    do: StageArtifacts.read_json(version) || %{}

  defp read_content(_version), do: %{}

  # The system of the version's `target` address, nil for none.
  defp target_system(%{"target" => %{"address" => %{"system" => system}}})
       when is_binary(system),
       do: String.slice(system, 0, @max_text)

  defp target_system(_content), do: nil

  # The schema the version was checked against: the entry of the type in the record of its
  # run's harness commit (`Apiary.Processes.run_record/1`), else the workspace's type
  # (`Apiary.Artifacts.push/5`).
  # shortcut: a version's schema is read when its stored file is first read, up to 3
  # queries each, cache it by process version and type when a list of 50 is slow
  defp schema_of(%{run: %DispatchRun{} = run} = version, type) do
    entry =
      run
      |> Processes.run_record()
      |> Processes.delivered_entries()
      |> Enum.find(&(&1["name"] == type))

    case entry do
      %{"json_schema" => %{} = schema} -> {:ok, schema}
      _none -> workspace_schema(version, type)
    end
  end

  defp schema_of(version, type), do: workspace_schema(version, type)

  defp workspace_schema(%{workspace_id: workspace_id}, type) do
    case Repo.one(
           from t in Type,
             where: t.workspace_id == ^workspace_id and t.name == ^type,
             select: t.json_schema
         ) do
      %{} = schema -> {:ok, schema}
      _none -> :none
    end
  end

  # The schema with no `draft` member: a pull request is always a draft, so no screen
  # shows it.
  defp without_hidden({:ok, %{"properties" => %{} = properties} = schema}),
    do: {:ok, %{schema | "properties" => Map.delete(properties, @hidden)}}

  defp without_hidden(other), do: other

  ## The plan's changes

  # The versions of the plans of the work item that count, oldest first, by the plan's
  # type: the artifacts named `main` of the types in `types`.
  defp plans(artifacts, types) do
    for %{name: "main", type: type, versions: versions} <- artifacts,
        type in types,
        into: %{} do
      {type, versions |> counted() |> Enum.reverse()}
    end
  end

  # Whether a read version has a commit with a `deliverable:` step whose text is not yet set.
  defp changes?(%{commits: %{entries: entries}}),
    do: Enum.any?(entries, &match?(%{step: {:change, _id, nil}}, &1))

  defp changes?(_read), do: false

  # The plan type each run of `versions` recorded (`run_harnesses.plan_type`), by the
  # run's id; a run with no walk or no type is not in the map. One query.
  defp plan_types(versions) do
    ids = for %{run_id: id} <- versions, is_binary(id), uniq: true, do: id

    if ids == [] do
      %{}
    else
      Repo.all(
        from h in RunHarness,
          where: h.dispatch_run_id in ^ids and not is_nil(h.plan_type),
          select: {h.dispatch_run_id, h.plan_type}
      )
      |> Map.new()
    end
  end

  # The read with the text of each change, where a commit has a `deliverable:` step: from the
  # version of `plans`, the run's plan type's versions (nil for a run with no plan type),
  # that was newest when the version was stored, read only now, and once.
  defp with_texts(%{commits: %{entries: entries}} = read, plans, version, state) do
    ids = for %{step: {:change, id, nil}} <- entries, uniq: true, do: id

    if ids == [] do
      {read, state}
    else
      plan =
        (plans || [])
        |> Enum.filter(&(DateTime.compare(&1.inserted_at, version.inserted_at) != :gt))
        |> List.last()

      {texts, state} =
        case plan do
          nil -> {%{}, state}
          plan -> fetch(state, {:plan, plan.public_id}, fn -> changes(plan) end)
        end

      entries =
        for entry <- entries do
          case entry do
            %{step: {:change, id, nil}} -> %{entry | step: {:change, id, texts[id]}}
            entry -> entry
          end
        end

      {put_commits(read, %{read.commits | entries: entries}), state}
    end
  end

  defp with_texts(read, _plans, _version, state), do: {read, state}

  defp put_commits(read, commits) do
    rows =
      for row <- read.rows do
        if row.primitive == :commits, do: %{row | value: commits}, else: row
      end

    %{read | rows: rows, commits: commits}
  end

  defp changes(%{files: [%{size: size} = file | _rest]}) when size <= @max_plan_bytes do
    with {:ok, source} <- Artifacts.open_file(file),
         {:ok, text} <- read(source) do
      deliverables(text)
    else
      _error -> %{}
    end
  end

  defp changes(_plan), do: %{}

  defp read(path) when is_binary(path), do: File.read(path)
  defp read(stream), do: {:ok, stream |> Enum.to_list() |> IO.iodata_to_binary()}

  @doc """
  The text of each change of a plan, by the id of its deliverable: the cells Id and
  Change of the first 200 rows of the table under `## Deliverables`, each text of at most
  200 characters. A row with another id form, or with no change text, is left out.
  """
  @spec deliverables(String.t()) :: %{String.t() => String.t()}
  def deliverables(markdown) when is_binary(markdown) do
    markdown
    |> String.split(~r/\r?\n/)
    |> Enum.drop_while(&(String.trim(&1) != "## Deliverables"))
    |> Enum.drop(1)
    |> Enum.take_while(&(not String.starts_with?(&1, "## ")))
    |> Enum.flat_map(&row/1)
    |> Enum.take(@max_plan_rows)
    |> Map.new()
  end

  defp row(line) do
    case line |> String.trim() |> cells() do
      [id, change | _rest] ->
        if id != "Id" and Regex.match?(@id, id) and change != "",
          do: [{id, String.slice(change, 0, @max_text)}],
          else: []

      _other ->
        []
    end
  end

  # The cells of a table row, `[]` for a line that is not one.
  defp cells("|" <> rest) do
    rest
    |> String.split(~r/(?<!\\)\|/)
    |> Enum.map(&(&1 |> String.replace("\\|", "|") |> String.trim()))
  end

  defp cells(_line), do: []

  ## The links

  # `rows`, of `versions`, with `link` on each commit and each reference, those of what the
  # adapter applied too: the address of its page (`Apiary.Integrations.Links.fill/3`), nil
  # for none. The templates are those of the adapter of the target that the version's run
  # ran in, so a version has its links before it is delivered.
  defp linked(rows, versions) do
    runs = Map.new(versions, &{&1.public_id, &1.run_id})
    collections = rows |> Enum.map(&[&1.rows, &1.delivery]) |> collections() |> Enum.uniq()
    places = places(Enum.map(rows, &runs[&1.id]), collections)

    for row <- rows do
      place = places[runs[row.id]]
      %{row | rows: link(row.rows, place), delivery: link(row.delivery, place)}
    end
  end

  # The link templates of each run of the queue in `run_ids` and the address of the target
  # that its adapter has for each of `collections`, by the run's id:
  # `%{links:, targets: %{collection => %{system:, path:}}}`. A run whose adapter has no
  # templates, or no such target, is not in the map. One query, kept out of the query log
  # (`log: false`), since an address may be event data.
  defp places(_run_ids, []), do: %{}

  defp places(run_ids, collections) do
    Repo.all(
      from(d in DispatchRun,
        join: own in Target,
        on: own.id == d.target_id,
        join: a in Node,
        on: a.id == own.adapter_id and not is_nil(a.links),
        join: t in Target,
        on: t.workspace_id == own.workspace_id and t.adapter_id == own.adapter_id,
        where: d.id in ^Enum.reject(run_ids, &is_nil/1),
        where: t.collection_external_ref in ^collections,
        select: {d.id, a.links, t.collection_external_ref, map(t, [:system, :path])}
      ),
      log: false
    )
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {id, [{_id, links, _ref, _target} | _rest] = found} ->
      {id, %{links: links, targets: Map.new(found, fn {_, _, ref, target} -> {ref, target} end)}}
    end)
  end

  # The collections of the commits and references in `value`, what `Apiary.Outputs` read.
  defp collections(%{collection: collection}), do: List.wrap(collection)
  defp collections(%{} = map), do: map |> Map.values() |> collections()
  defp collections(list) when is_list(list), do: Enum.flat_map(list, &collections/1)
  defp collections({:delivered, reply}), do: collections(reply)
  defp collections(_value), do: []

  # `value` with `link` on each commit and reference in it, from `place`, the version's run
  # in `places/2`.
  defp link(%{collection: collection, system: system} = reference, place) do
    path = Map.get(reference, :path) || Map.get(reference, :commit)

    url =
      place && Links.fill(place.links, %{system: system, path: path}, place.targets[collection])

    Map.put(reference, :link, url)
  end

  defp link(%{} = map, place), do: Map.new(map, fn {key, value} -> {key, link(value, place)} end)
  defp link(list, place) when is_list(list), do: Enum.map(list, &link(&1, place))
  defp link({:delivered, reply}, place), do: {:delivered, link(reply, place)}
  defp link(value, _place), do: value

  ## The Builds on line

  # The Builds on line of the Commits entry of a read, of a version of the run `run_id`: the
  # head of an earlier version when its commit is that version's, at the same destination,
  # and the version is not of the same run (a version with no run skips none); else where the
  # work starts, unless a version that was not read may have the commit as its head, or a run
  # pushed the commit, as its merge of the base (`hidden?`). `base.line` is
  # `{:head, attempt}`, `:start` or `:unknown`.
  defp based(
         %{commits: %{base: %{} = base} = commits, target: target} = read,
         run_id,
         heads,
         hidden?
       ) do
    others = Enum.reject(heads, &(&1.run_id == run_id and not is_nil(run_id)))

    line =
      case Enum.find(others, &(&1.commit == base.commit and &1.where == target)) do
        %{attempt: attempt} when is_integer(attempt) -> {:head, attempt}
        _none -> if hidden?, do: :unknown, else: :start
      end

    put_commits(read, %{commits | base: Map.put(base, :line, line)})
  end

  defp based(read, _run_id, _heads, _hidden?), do: read

  # The head of a row, of a version of the run `run_id`, to find the Builds on line of the
  # rows after it.
  defp heads(%{rows: rows, target: target, attempt: attempt}, run_id) do
    case Enum.find(rows, &(&1.primitive == :commits)) do
      %{value: %{head: head}} when is_binary(head) ->
        [%{commit: head, where: target, attempt: attempt, run_id: run_id}]

      _none ->
        []
    end
  end
end

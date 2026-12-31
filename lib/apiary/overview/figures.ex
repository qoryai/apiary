defmodule Apiary.Overview.Figures do
  # The graphs of the Overview (`Apiary.Overview.days/3` and `Apiary.Overview.work/3`, which
  # say what they count).
  @moduledoc false

  import Ecto.Query
  import Apiary.Days, only: [sql_day: 2]
  import Apiary.Runs.Worked, only: [run_ended_at: 1]

  alias Apiary.{Days, Features, Processes, Repo, Stages}
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Kinds.Runtimes
  alias Apiary.Runs.{Run, Worked}
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems.{WorkItem, WorkItemProcess}

  @days 14

  # The runs of the scope's workspace, bound as `:run`, but a test work item's, that count on
  # a day of the range.
  defp runs(%Scope{organisation: organisation, workspace: workspace}, {from, to}) do
    from r in Run,
      as: :run,
      left_join: d in DispatchRun,
      on: d.id == r.dispatch_run_id,
      left_join: w in WorkItem,
      on: w.id == d.work_item_id,
      where: r.organisation_id == ^organisation.id and r.workspace_id == ^workspace.id,
      where: is_nil(w.id) or not w.test,
      where: coalesce(r.started_at, r.inserted_at) >= ^from,
      where: coalesce(r.started_at, r.inserted_at) < ^to
  end

  # The fourteen days to `today`, and the moments they span in `zone`.
  defp window(today, zone) do
    days = for back <- (@days - 1)..0//-1, do: Date.add(today, -back)
    {from, _to} = Days.range(hd(days), zone)
    {_from, to} = Days.range(today, zone)
    {days, {from, to}}
  end

  ## The days

  @spec days(Scope.t(), Date.t(), String.t()) :: Apiary.Overview.days()
  def days(scope, today, zone) do
    {days, range} = window(today, zone)
    by_day = scope |> runs(range) |> by_day(zone) |> Map.new(&{&1.day, &1})
    finished = finished(scope, range)
    done = Enum.group_by(finished, &Days.day_of(&1.closed_at, zone))
    facts = Map.values(by_day)

    %{
      days:
        for date <- days do
          facts = by_day[date]
          of_day = Map.get(done, date, [])

          %{
            date: date,
            cost: facts && facts.cost,
            runs: if(facts, do: facts.runs, else: 0),
            failed: if(facts, do: facts.failed, else: 0),
            done: length(of_day)
          }
          |> Map.merge(shares(of_day))
        end,
      cost: facts |> Enum.map(& &1.cost) |> sum(),
      runs: facts |> Enum.map(& &1.runs) |> Enum.sum(),
      failed: facts |> Enum.map(& &1.failed) |> Enum.sum(),
      done: length(finished),
      cost_per_done: average_cost(finished),
      to_done: average(finished, & &1.to_done),
      without_cost: without_cost(runs(scope, range))
    }
    |> Map.merge(shares(finished))
  end

  # The runs of `query` by the day they count on. Each run with whether a fault in Qory
  # stopped it first: a condition with parameters cannot be grouped by in the query that
  # selects it.
  defp by_day(query, zone) do
    each =
      from r in query,
        select: %{
          day: sql_day(coalesce(r.started_at, r.inserted_at), ^zone),
          state: r.state,
          cost: r.cost_usd
        }

    each = select_merge(each, ^%{paused: StopCause.paused_condition()})

    Repo.all(
      from r in subquery(each),
        group_by: r.day,
        select: %{
          day: r.day,
          runs: count(),
          failed: filter(count(), r.state in ^Run.ended_badly_states() and not r.paused),
          cost: sum(r.cost)
        }
    )
  end

  # The programs of the runs of `query` that report no cost: none of their runs has one, and
  # one that completed would have. A run that stopped before its first report says nothing of
  # its program. Each by its name in the catalogue, else as the runs name it.
  defp without_cost(query) do
    for %{runtime: runtime, runs: n} <-
          Repo.all(
            from r in query,
              where: not is_nil(r.runtime) and not is_nil(r.started_at),
              group_by: r.runtime,
              having:
                count(r.cost_usd) == 0 and
                  filter(count(), r.state in ^Run.ended_well_states()) > 0,
              order_by: [desc: count(), asc: r.runtime],
              select: %{runtime: r.runtime, runs: count()}
          ) do
      case Runtimes.fetch(runtime) do
        {:ok, %{title: title}} -> %{program: title, runs: n}
        :error -> %{program: runtime, runs: n}
      end
    end
  end

  # The work items, but the test ones, whose last stage finished in the range, each with the
  # seconds from its take in to its end (`to_done`), those in which a run worked on it
  # (`agents`), and the `cost` of all its runs.
  defp finished(%Scope{workspace: workspace}, {from, to}) do
    work_items =
      Repo.all(
        from w in finished_query(workspace),
          where: w.closed_at >= ^from and w.closed_at < ^to and not w.test,
          select: %{id: w.id, taken_in_at: w.taken_in_at, closed_at: w.closed_at}
      )

    runs =
      Repo.all(
        from r in Run,
          join: d in DispatchRun,
          on: d.id == r.dispatch_run_id,
          where: d.work_item_id in ^Enum.map(work_items, & &1.id),
          select: %{
            work_item_id: d.work_item_id,
            from: r.started_at,
            to: type(coalesce(run_ended_at(r), r.lost_at), :utc_datetime_usec),
            cost: r.cost_usd
          }
      )
      |> Enum.group_by(& &1.work_item_id)

    for %{id: id, taken_in_at: taken_in_at, closed_at: closed_at} <- work_items do
      of_item = Map.get(runs, id, [])

      %{
        closed_at: closed_at,
        to_done: max(DateTime.diff(closed_at, taken_in_at), 0),
        agents: worked(of_item, taken_in_at, closed_at),
        cost: of_item |> Enum.map(& &1.cost) |> sum()
      }
    end
  end

  @doc """
  finished_query/1 is the work items of `workspace` whose last stage finished
  (`Apiary.WorkItems.Finished`), the test ones too, with their place as the second binding.
  """
  @spec finished_query(Apiary.Organisations.Workspace.t()) :: Ecto.Query.t()
  def finished_query(workspace) do
    from w in WorkItem,
      join: p in WorkItemProcess,
      on: p.id == w.taken_in_work_item_process_id,
      where: w.organisation_id == ^workspace.organisation_id and w.workspace_id == ^workspace.id,
      where: w.state == :closed and is_nil(w.closed_by_id),
      where: p.stage_state == :done
  end

  # The seconds between `from` and `to` in which one of `runs` at least worked.
  defp worked(runs, from, to) do
    spans =
      for %{from: %DateTime{} = start, to: %DateTime{} = stop} <- runs do
        {Enum.max([start, from], DateTime), Enum.min([stop, to], DateTime)}
      end

    {seconds, _until} =
      spans
      |> Enum.sort_by(&elem(&1, 0), DateTime)
      |> Enum.reduce({0, from}, fn {start, stop}, {seconds, until} ->
        start = Enum.max([start, until], DateTime)

        if DateTime.after?(stop, start),
          do: {seconds + DateTime.diff(stop, start), stop},
          else: {seconds, until}
      end)

    seconds
  end

  # What `finished` took on average, agents' time and the rest, which add up to `to_done`.
  defp shares(finished) do
    agents = average(finished, & &1.agents)
    %{agents: agents, waiting: agents && average(finished, & &1.to_done) - agents}
  end

  defp average([], _field), do: nil

  defp average(finished, field),
    do: round(Enum.sum_by(finished, field) / length(finished))

  defp average_cost(finished) do
    if cost = finished |> Enum.map(& &1.cost) |> sum(),
      do: Decimal.div(cost, length(finished))
  end

  # The sum of the costs that are there, nil for none.
  defp sum(costs) do
    case Enum.reject(costs, &is_nil/1) do
      [] -> nil
      costs -> Enum.reduce(costs, &Decimal.add/2)
    end
  end

  ## Where the work was

  @spec work(Scope.t(), Date.t(), String.t()) :: [Apiary.Overview.bar()]
  def work(%Scope{workspace: workspace} = scope, today, zone) do
    {_days, range} = window(today, zone)
    sums = scope |> runs(range) |> sums()
    version = if Features.on?(:workflow_model), do: Processes.current(workspace)
    known = Processes.by_id(workspace, version, for(%{key: key} <- sums, uniq: true, do: key))
    names = if sums == [], do: %{}, else: Stages.workflow_names(workspace)

    of_bar = Enum.group_by(sums, &bar_key(known, &1.key))

    bars =
      for {{kind, key}, sums} <- of_bar, into: %{} do
        {whole, workflows} = Enum.split_with(sums, & &1.whole)
        name = name(known[key]) || key
        {key, bar(key, name, kind, whole, workflows(workflows, names))}
      end

    stages =
      for %{"id" => id, "name" => name} <- Processes.take_in_process(version)["stages"] || [],
          do: Map.get(bars, id, bar(id, name, :stage, [], []))

    processes = for %{"id" => id} <- Processes.processes(version), bar = bars[id], do: bar

    # What ran and the current process doesn't have, a trial's stages and processes among
    # them, so the bars add up to all that ran.
    placed = Enum.map(stages ++ processes, & &1.key)

    left =
      bars
      |> Map.drop(placed)
      |> Map.values()
      |> Enum.sort_by(&{-&1.seconds, &1.name, &1.key})
      |> Enum.group_by(& &1.kind)

    stages ++
      Map.get(left, :stage, []) ++
      processes ++ Map.get(left, :process, []) ++ Map.get(left, :removed, [])
  end

  # The sums of the sessions of the runs of `query` (`Apiary.Runs.Worked`), by the `key` they
  # worked at: a stage's id, or a process's for a start run and for a run of the row of a
  # process beside the stage; and, in the same read, by the key and the workflow. `whole` is
  # whether a row is of the key alone.
  defp sums(query) do
    sessions =
      from s in subquery(Worked.sessions(query)),
        left_join: p in WorkItemProcess,
        on: p.id == s.work_item_process_id,
        where: not is_nil(s.dispatch_run_id),
        select: %{
          key: coalesce(p.process_id, coalesce(s.stage_id, s.list_entry_id)),
          workflow: s.workflow,
          run_id: s.run_id,
          seconds:
            fragment(
              "greatest(extract(epoch FROM ? - ?), 0)",
              s.ended_at,
              s.started_at
            ),
          cost: s.cost_usd
        }

    Repo.all(
      from s in subquery(sessions),
        where: not is_nil(s.key),
        group_by: fragment("GROUPING SETS ((?), (?, ?))", s.key, s.key, s.workflow),
        select: %{
          key: s.key,
          workflow: s.workflow,
          whole: fragment("grouping(?) = 1", s.workflow),
          runs: count(s.run_id, :distinct),
          seconds: type(coalesce(sum(s.seconds), 0), :float),
          cost: sum(s.cost)
        }
    )
  end

  # The bar that a key counts in: a stage of the process that starts at take in, its bar; a
  # stage of another process, that process's; what the process no longer has, a removed one
  # by the same rule.
  defp bar_key(known, key) do
    case known[key] do
      nil ->
        {:removed, key}

      %{stage: %{}, process: process, removed: removed} ->
        if Processes.take_in?(process),
          do: {if(removed, do: :removed, else: :stage), key},
          else: process_key(known, process["id"])

      %{stage: nil, process: process} ->
        process_key(known, process["id"])
    end
  end

  defp process_key(known, id),
    do: {if(match?(%{removed: false}, known[id]), do: :process, else: :removed), id}

  defp name(%{stage: %{"name" => name}}), do: name
  defp name(%{process: process}), do: process["name"]
  defp name(nil), do: nil

  defp bar(key, name, kind, whole, workflows) do
    %{
      key: key,
      name: name,
      kind: kind,
      seconds: seconds(whole),
      runs: Enum.sum_by(whole, & &1.runs),
      cost: whole |> Enum.map(& &1.cost) |> sum(),
      workflows: workflows
    }
  end

  defp workflows(sums, names) do
    for {id, sums} <- Enum.group_by(sums, & &1.workflow), is_binary(id) do
      %{
        id: id,
        name: Stages.workflow_name(names, id),
        seconds: seconds(sums),
        runs: Enum.sum_by(sums, & &1.runs),
        cost: sums |> Enum.map(& &1.cost) |> sum()
      }
    end
    |> Enum.sort_by(&{-&1.seconds, -&1.runs, &1.name, &1.id})
  end

  defp seconds(sums), do: sums |> Enum.sum_by(& &1.seconds) |> round()
end

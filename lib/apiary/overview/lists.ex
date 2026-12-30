defmodule Apiary.Overview.Lists do
  # The four lists of the Overview (`Apiary.Overview.lists/2`): where each live work item
  # stands is `Apiary.WorkItems.Standing`'s rule, and this module gives the rows their times
  # and names.
  @moduledoc false

  import Ecto.Query

  alias Apiary.{Access, Adapters, Features, Processes, Repo, Stages}
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Artifacts.{Artifact, Version}
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Connections.Connection
  alias Apiary.Explore.Questions
  alias Apiary.Nodes.Node
  alias Apiary.Overview.Figures
  alias Apiary.Runs.{Run, Worked}
  alias Apiary.Stages.Escalation
  alias Apiary.WorkItems.{Standing, WorkItem}

  @rows 5
  @done_rows 8

  @spec read(Scope.t(), DateTime.t()) :: Apiary.Overview.lists()
  def read(%Scope{workspace: workspace} = scope, now) do
    if Access.can?(scope, :"work_item.read", workspace) do
      entries = Standing.entries(scope)
      holds = Standing.holds(workspace, entries, now)
      lists = Enum.group_by(entries, &Standing.list(&1, holds))
      stopped_at = stopped_at(entries)

      %{
        waiting: waiting(Map.get(lists, :waiting, []), stopped_at),
        progress: progress(Map.get(lists, :progress, []), stopped_at, workspace),
        stopped: stopped(Map.get(lists, :stopped, []), stopped_at) ++ held(entries, holds),
        done: done(workspace)
      }
      |> Map.update!(:stopped, fn rows -> Enum.sort_by(rows, &at(&1.since)) end)
    else
      %{
        waiting: %{count: 0, rows: []},
        progress: %{count: 0, rows: []},
        stopped: [],
        done: %{rows: [], more?: false}
      }
    end
  end

  # A time to sort by, the unknown first.
  defp at(nil), do: 0
  defp at(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)

  defp work_item(%{public_id: id, number: number, title: title, test: test}),
    do: %{id: id, number: number, title: title, test: test}

  # When each row of `entries` that stopped did so, by the work item and the row.
  defp stopped_at(entries) do
    case for(e <- entries, Enum.any?(e.asks, &(&1.act == :decide)), do: e.work_item.id) do
      [] ->
        %{}

      ids ->
        Repo.all(
          from e in Escalation,
            join: w in WorkItem,
            on: w.id == e.work_item_id,
            where: e.work_item_id in ^ids and is_nil(e.resolved_at),
            select:
              {{e.work_item_id,
                coalesce(e.work_item_process_id, w.taken_in_work_item_process_id)}, e.inserted_at}
        )
        |> Map.new()
    end
  end

  # When the row of `ask` came to ask: its stop, else the last change of its place.
  defp since(%{row: nil}, work_item, _stopped_at), do: work_item.updated_at

  defp since(%{act: act, row: row}, work_item, stopped_at),
    do: (act == :decide && stopped_at[{work_item.id, row.id}]) || row.updated_at

  ## Waiting on you

  defp waiting(entries, stopped_at) do
    rows =
      for %{work_item: work_item, asks: asks} <- entries do
        {ask, since} =
          asks
          |> Enum.filter(& &1.reader)
          |> Enum.map(&{&1, since(&1, work_item, stopped_at)})
          |> Enum.min_by(&elem(&1, 1), DateTime)

        %{work_item: work_item, ask: ask, since: since}
      end
      |> Enum.sort_by(& &1.since, DateTime)
      |> Enum.take(@rows)

    %{
      count: length(entries),
      rows:
        for(
          %{work_item: work_item, ask: ask} = row <- rows,
          do: %{row | work_item: work_item(work_item), ask: ask(ask, work_item)}
        )
    }
  end

  defp ask(%{act: :answer, row: row}, work_item), do: {:answer, questions(work_item, row)}
  defp ask(%{act: act, name: name}, _work_item), do: {act, name}

  # How many questions the row waits on, as its page lists them: read for the rows shown
  # alone, as each is in a file.
  defp questions(work_item, row) do
    at = if row, do: Stages.at_row(work_item, row), else: work_item

    with {:ok, {_version, document}} <- Questions.current(work_item),
         runs = Questions.counted_take_in_runs(work_item.id, work_item.take_in),
         [_ | _] = open <- Stages.row_questions(at, Questions.open_in_take_in(document, runs)) do
      length(open)
    else
      _none_read -> nil
    end
  end

  ## In progress

  defp progress(entries, stopped_at, workspace) do
    shown =
      entries
      |> Enum.map(&at_work(&1, stopped_at))
      |> Enum.sort_by(& &1.since, {:desc, DateTime})
      |> Enum.take(@rows)

    members = for %{member_id: id} when is_binary(id) <- shown, do: id

    members =
      if members == [],
        do: %{},
        else: Map.new(Repo.all(from u in User, where: u.id in ^members), &{&1.id, &1})

    running =
      for %{run: %{state: :handed_over} = run} <- shown, do: run

    results = change_results(for %{change: %{} = change} <- shown, do: change)
    workflows = workflows(running)
    names = if running == [], do: %{}, else: Stages.workflow_names(workspace)

    rows =
      for %{work_item: work_item, stage: stage, since: since} = row <- shown do
        doing =
          cond do
            member = members[row.member_id] -> {:member, member}
            row.change -> {:result, results[row.change.id]}
            row.run == nil -> nil
            row.run.state != :handed_over -> :queued
            id = workflows[row.run.id] -> {:workflow, Stages.workflow_name(names, id)}
            true -> nil
          end

        %{work_item: work_item(work_item), stage: stage, doing: doing, since: since}
      end

    %{count: length(entries), rows: rows}
  end

  # The one thing that goes on with the work item of `entry`, with its `stage` and `since`
  # when: the member who has it (`member_id`), its `run`, the wait for another system, with
  # the `change` request it is for, or the first wait for another person.
  defp at_work(%{work_item: work_item, name: name} = entry, stopped_at) do
    row = %{work_item: work_item, stage: name, member_id: nil, run: nil, change: nil}

    case entry do
      %{work_item: %{member_id: id, member_since: %DateTime{} = at}} when is_binary(id) ->
        Map.merge(row, %{member_id: id, since: at})

      %{running: true, run: run} ->
        Map.merge(row, %{run: run, since: started_at(entry)})

      %{outside: [%{row: %{updated_at: at}} = wait | _rest]} ->
        Map.merge(row, %{stage: wait.name, change: wait.change, since: at})

      %{asks: [ask | _rest]} ->
        Map.merge(row, %{stage: ask.name, since: since(ask, work_item, stopped_at)})

      _entry ->
        Map.put(row, :since, started_at(entry))
    end
  end

  # The workflow that each of the runs of the queue `running` runs now, by the run's id: its
  # newest session's, else the one it starts with, as the Runs list shows it.
  defp workflows([]), do: %{}

  defp workflows(running) do
    runs = from r in Run, as: :run, where: r.dispatch_run_id in ^Enum.map(running, & &1.id)

    Repo.all(
      from s in subquery(Worked.sessions(runs)),
        distinct: s.dispatch_run_id,
        order_by: [asc: s.dispatch_run_id, desc: s.session_number],
        select: {s.dispatch_run_id, s.workflow}
    )
    |> Map.new()
  end

  defp started_at(%{started_at: %DateTime{} = at}), do: at
  defp started_at(%{run: %{queued_at: %DateTime{} = at}}), do: at
  defp started_at(%{place: %{updated_at: at}}), do: at
  defp started_at(%{work_item: %{updated_at: at}}), do: at

  ## Stopped

  defp stopped(entries, stopped_at) do
    for %{work_item: work_item, name: name, run: run} = entry <- entries do
      {why, since} =
        if entry.paused do
          stops = for %{act: :decide} = ask <- entry.asks, do: since(ask, work_item, stopped_at)
          {:paused, Enum.min(stops, DateTime, fn -> work_item.updated_at end)}
        else
          {{:no_machine, name}, run.queued_at}
        end

      %{subject: {:work_item, work_item(work_item)}, why: why, since: since}
    end
  end

  # The silent machines and the providers that hold a run of `entries`, each once: a machine
  # since it was last heard from, a provider since its first run waits.
  defp held(entries, holds) do
    held = for %{run: %{id: id} = run} <- entries, hold = holds[id], do: {hold, run}

    machines =
      for({{:silent, machines}, _run} <- held, machine <- machines, do: machine)
      |> Enum.group_by(& &1.node.id)

    providers =
      for({{:provider, id, why}, run} <- held, do: {id, why, run.queued_at})
      |> Enum.group_by(&elem(&1, 0))

    rows =
      if providers == %{},
        do: [],
        else: Repo.all(from c in Connection, where: c.public_id in ^Map.keys(providers))

    for(
      {_id, [%{node: node, seen_at: at} | _rest] = waits} <- machines,
      do: %{subject: {:node, node}, why: {:waits, length(waits)}, since: at}
    ) ++
      for provider <- rows,
          [{_id, why, _at} | _rest] = waits <- [providers[provider.public_id]] do
        since = waits |> Enum.map(&elem(&1, 2)) |> Enum.min(DateTime)
        %{subject: {:provider, provider}, why: why, since: since}
      end
  end

  ## Done

  defp done(workspace) do
    {rows, more} =
      Repo.all(
        from [w, p] in Figures.finished_query(workspace),
          where: w.id not in subquery(Standing.passed_tests(workspace)),
          order_by: [desc: w.closed_at, desc: w.id],
          limit: ^(@done_rows + 1),
          select: %{
            work_item: struct(w, [:id, :public_id, :number, :title, :test]),
            stage_id: p.stage_id,
            at: w.closed_at
          }
      )
      |> Enum.split(@done_rows)

    results = results(workspace, rows)

    %{
      rows:
        for(
          %{work_item: work_item, at: at} <- rows,
          do: %{work_item: work_item(work_item), result: results[work_item.id], at: at}
        ),
      more?: more != []
    }
  end

  defp results(_workspace, []), do: %{}

  # What each work item made: the newest change request that its runs opened, one that was
  # accepted before any other and a closed one last; else the newest version of an output of
  # its last stage.
  defp results(workspace, rows) do
    ids = for %{work_item: %{id: id}} <- rows, do: id

    changes =
      Repo.all(
        from c in ChangeRequest,
          where: c.work_item_id in ^ids and c.origin == :run and not is_nil(c.url),
          distinct: c.work_item_id,
          order_by: [
            asc: c.work_item_id,
            asc:
              fragment("array_position(ARRAY['accepted', 'open', 'closed'], ?::text)", c.state),
            desc: c.opened_at,
            desc: c.id
          ]
      )

    results = change_results(changes)
    changed = Map.new(changes, &{&1.work_item_id, results[&1.id]})

    rows
    |> Enum.reject(&is_map_key(changed, &1.work_item.id))
    |> artifacts(workspace)
    |> Map.merge(changed)
  end

  # Each of `changes` as a result, by its id, with what its integration calls one.
  defp change_results([]), do: %{}

  defp change_results(changes) do
    ids = for %{adapter_id: id} when is_binary(id) <- changes, uniq: true, do: id
    adapters = Map.new(Repo.all(from n in Node, where: n.id in ^ids), &{&1.id, &1})

    Map.new(changes, fn change ->
      adapter = adapters[change.adapter_id]

      {change.id,
       %{
         label: change.external_ref,
         noun: adapter && Adapters.change_noun(adapter, List.wrap(change.change_kind)),
         url: change.url,
         artifact: nil
       }}
    end)
  end

  defp artifacts([], _workspace), do: %{}

  defp artifacts(rows, workspace) do
    stages = Map.new(rows, &{&1.work_item.id, &1.stage_id})
    version = if Features.on?(:workflow_model), do: Processes.current(workspace)
    known = Processes.by_id(workspace, version, Enum.uniq(Map.values(stages)))

    outputs = fn id ->
      for %{"type" => type} <- get_in(known, [stages[id], :stage, "outputs"]) || [], do: type
    end

    versions =
      Repo.all(
        from v in Version,
          join: a in Artifact,
          on: a.id == v.artifact_id,
          where: a.work_item_id in ^Map.keys(stages) and a.workspace_id == ^workspace.id,
          distinct: a.id,
          order_by: [asc: a.id, desc: v.number],
          select: %{
            work_item_id: a.work_item_id,
            id: a.public_id,
            version_id: v.public_id,
            type: a.type,
            name: a.name,
            number: v.number,
            withdrawn: v.withdrawn,
            at: v.inserted_at
          }
      )

    for {id, versions} <- Enum.group_by(versions, & &1.work_item_id),
        made = Enum.filter(versions, &(not &1.withdrawn and &1.type in outputs.(id))),
        made != [],
        into: %{} do
      newest = Enum.max_by(made, & &1.at, DateTime)
      artifact = Map.take(newest, [:id, :version_id, :type, :name, :number])
      {id, %{label: newest.type, noun: nil, url: nil, artifact: artifact}}
    end
  end
end

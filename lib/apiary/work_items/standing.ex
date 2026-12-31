defmodule Apiary.WorkItems.Standing do
  # Standing is the one rule for where each live work item of a workspace stands: stopped,
  # waiting for the reader, or in progress. The Work items page's view Waiting
  # on you and the number beside Work items in the sidebar (`Apiary.WorkItems.WorkList`)
  # and the lists of the Overview (`Apiary.Overview`) all read it.
  #
  # **What a row asks for** (`asks`, `t:ask/0`). A work item asks at its place in the
  # taken-in process, and at the live row of each other process that runs on it:
  #
  #   * `:approve`, at the gate of any stage, while no run works at it. The proposal at
  #     Explore's gate is one. A gate that its change requests pass
  #     (`Apiary.Stages.AcceptedGate`) asks for nothing while one of them may still be
  #     accepted: the work item then waits for the system that has them (`outside`);
  #   * `:answer`, where a run asked questions;
  #   * `:decide`, where a stage stopped for a person, where Explore ended with no proposal
  #     (no result, lost, at its time limit, cancelled or its attempts used), where the start
  #     run of a work item taken in from a change request ended, and in a stage that the
  #     process no longer has. A stopped process beside the stage asks only as the work item's
  #     page shows it (`Apiary.Stages.stopped_beside/1`). Neither stop asks while a run of a
  #     process beside the stage works in its place (`Apiary.Stages.works_beside/1`);
  #   * `:add`, where an input or a workflow is missing.
  #
  # At Explore the words of `Apiary.WorkItems.Explore` say what the place asks, as the pages
  # read them.
  #
  # **Who it asks.** The approvers that the stage's gate lists, those whom `Apiary.Access`
  # allows `work_item.confirm` at Explore's gate and `gate.approve` elsewhere; where the
  # gate lists no one, the work item's owner. So for answers and additions too, which every
  # member may give.
  #
  # **One list only** (`list/2`). A stop of Qory's (`Apiary.Stages.paused_work_items/1`), or a
  # run of the stage that no machine can start, comes before what the reader is asked. Every
  # other live work item is in progress: a run or a member works on it, or it waits for another
  # system or another person. So none is missing, but a test work item whose latest run passed
  # (`passed_tests/1`): it did its job, though its run's end leaves it live, and it stands
  # nowhere until it runs again. Any other test work item is one like any other.
  #
  # **The reads** are the same few for any number of work items, but for the shortcut of
  # `Apiary.Stages.stopped_beside/1`, and those for escalations, gates, machines and keys are
  # made only where a work item needs them. No function here checks access: the caller does.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, warn: false

  alias Apiary.{Access, Features, MachineTypes, Processes, Repo, Stages}
  alias Apiary.Accounts.Scope
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Instance
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{Liveness, Run, Waiting}
  alias Apiary.Stages.{AcceptedGate, Approvers}
  alias Apiary.WorkItems.{Explore, WorkItem, WorkItemProcess}
  alias Apiary.WorkspaceSetup

  @typedoc """
  What a row asks of a person: `act`, the `name` of its stage, or of its process for a start
  run, nil for a workspace with no process, `row` its process row, nil for a work item that
  no stage has, and `reader`, whether it asks the scope's person.
  """
  @type ask :: %{
          act: :approve | :answer | :decide | :add,
          name: String.t() | nil,
          row: WorkItemProcess.t() | nil,
          reader: boolean
        }

  @typedoc """
  A live work item: `place` its row in the taken-in process, or the row of a process that runs
  beside it while that place neither works nor waits; `name` the name of its stage there,
  `running` whether that stage works or waits to, `run` the stage's run that has not ended,
  with when it started (`started_at`, nil before), `asks`, `outside`, each row at a gate that
  waits for another system, with its stage's name and what it waits for there, nil for
  nothing with an address, and `paused`, whether a fault in Qory stopped it.
  """
  @type entry :: %{
          work_item: WorkItem.t(),
          place: WorkItemProcess.t() | nil,
          name: String.t() | nil,
          running: boolean,
          run: DispatchRun.t() | nil,
          started_at: DateTime.t() | nil,
          asks: [ask],
          outside: [
            %{row: WorkItemProcess.t(), name: String.t() | nil, change: ChangeRequest.t() | nil}
          ],
          paused: boolean
        }

  @typedoc """
  What holds a waiting run: no machine can start it, the machines that can are silent, or
  each key of its model provider needs a person.
  """
  @type hold ::
          :no_machine
          | {:silent, [%{node: Apiary.Nodes.Node.t(), seen_at: DateTime.t() | nil}]}
          | {:provider, String.t(), :sign_in | :new_key}

  @work_item_fields [
    :id,
    :public_id,
    :number,
    :title,
    :test,
    :state,
    :take_in,
    :owner_id,
    :member_id,
    :member_since,
    :organisation_id,
    :workspace_id,
    :source_change_request_id,
    :taken_in_work_item_process_id,
    :updated_at
  ]

  # waiting/1 is what waits for the scope's person among the live work items of its
  # workspace: their `ids`, with the ids of the first stage of the process (`explore`) and of
  # the stages whose gate lists approvers (`listed`), as the work items were read by.
  @doc false
  @spec waiting(Scope.t()) :: %{
          ids: [Ecto.UUID.t()],
          explore: String.t() | nil,
          listed: [String.t()]
        }
  def waiting(%Scope{workspace: %Workspace{} = workspace} = scope) do
    live = live(workspace)
    process = process(scope, live)
    waiting = for entry <- entries(scope, live, process), list(entry, %{}) == :waiting, do: entry
    holds = holds(workspace, waiting, DateTime.utc_now())

    %{
      ids: for(entry <- waiting, list(entry, holds) == :waiting, do: entry.work_item.id),
      explore: process.explore,
      listed: process.listed
    }
  end

  # list/2 is the list that `entry` stands in, with `holds` of `holds/3`: `:held` for one whose
  # run waits for a machine or a provider that stands in Stopped in its place. A run of a
  # process beside a stage that asks a person is not the stage's: what it waits for hides
  # nothing that the reader is asked.
  @doc false
  @spec list(entry, %{Ecto.UUID.t() => hold}) :: :stopped | :waiting | :progress | :held
  def list(%{paused: true}, _holds), do: :stopped

  def list(entry, holds) do
    hold = entry.run && holds[entry.run.id]

    cond do
      hold == :no_machine and (entry.running or entry.asks == []) -> :stopped
      Enum.any?(entry.asks, & &1.reader) -> :waiting
      hold == :no_machine -> :stopped
      hold != nil -> :held
      true -> :progress
    end
  end

  # passed_tests/1 is the ids of the workspace's test work items whose latest run passed, as
  # `Apiary.WorkspaceSetup.test_passed?/1` has it.
  @doc false
  @spec passed_tests(Workspace.t()) :: Ecto.Query.t()
  def passed_tests(%Workspace{} = workspace) do
    from d in WorkspaceSetup.passed_test_runs(workspace),
      left_join: later in DispatchRun,
      on:
        later.work_item_id == d.work_item_id and
          (later.take_in > d.take_in or
             (later.take_in == d.take_in and later.attempt > d.attempt)),
      where: is_nil(later.id),
      select: d.work_item_id
  end

  # entries/1 is every live work item of the scope's workspace that stands in a list.
  @doc false
  @spec entries(Scope.t()) :: [entry]
  def entries(%Scope{workspace: %Workspace{} = workspace} = scope) do
    live = live(workspace)
    entries(scope, live, process(scope, live))
  end

  defp entries(_scope, [], _process), do: []

  defp entries(%Scope{workspace: workspace} = scope, live, process) do
    escalated =
      for {work_item, rows, _status} <- live,
          Enum.any?(rows, &(&1.stage_state == :escalated)),
          do: work_item.id

    runs = active_runs(for {work_item, _rows, _status} <- live, do: work_item.id)
    works = Stages.works_beside(escalated)
    stopped = escalated -- Map.keys(works)

    read = %{
      process: process,
      runs: runs,
      works: works,
      beside: if(stopped == [], do: %{}, else: Stages.stopped_beside(stopped)),
      paused: Stages.paused_work_items(stopped),
      outside: outside(live, process, runs),
      start: start_name(workspace, live)
    }

    for item <- live, do: entry(item, scope, read)
  end

  # Each live work item, but the passed tests, with its live process rows, the taken-in one
  # first where it has one, and its status at Explore.
  defp live(%Workspace{id: workspace_id, organisation_id: organisation_id} = workspace) do
    from(w in WorkItem,
      as: :work_item,
      left_join: p in WorkItemProcess,
      as: :place,
      on: p.id == w.taken_in_work_item_process_id,
      left_join: b in WorkItemProcess,
      as: :beside,
      on: b.work_item_id == w.id and is_nil(b.ended_at) and (is_nil(p.id) or b.id != p.id),
      where: w.organisation_id == ^organisation_id and w.workspace_id == ^workspace_id,
      where: w.state == :exploring and w.id not in subquery(passed_tests(workspace)),
      order_by: [w.id, b.inserted_at, b.id]
    )
    |> Explore.with_status()
    |> select([work_item: w, place: p, beside: b, explore_status: s], {
      struct(w, ^@work_item_fields),
      p,
      b,
      s.status
    })
    |> Repo.all()
    |> Enum.chunk_by(fn {work_item, _place, _beside, _status} -> work_item.id end)
    |> Enum.map(fn [{work_item, place, _beside, status} | _rest] = rows ->
      beside = for {_work_item, _place, row, _status} <- rows, do: row
      {work_item, Enum.reject([place | beside], &is_nil/1), Explore.status_of(status)}
    end)
  end

  # What the rows read of the workspace's process: `explore`, the id of its first stage; its
  # `stages` (`Apiary.Processes.by_id/3`); and the ids of the stages whose gate lists
  # approvers (`listed`), with those where the reader may confirm and approve. Nothing with
  # the workflow model off.
  defp process(%Scope{workspace: workspace} = scope, live) do
    version = if live != [] and Features.on?(:workflow_model), do: Processes.current(workspace)
    ids = for {_, rows, _} <- live, %{stage_id: id} when is_binary(id) <- rows, uniq: true, do: id
    stages = Processes.by_id(workspace, version, ids)

    listed =
      for {id, %{stage: %{} = stage, version: ^version}} <- stages,
          is_list(Approvers.listed(stage)) do
        {id,
         %WorkItem{
           organisation_id: workspace.organisation_id,
           workspace_id: workspace.id,
           stage_id: id,
           process_version: version
         }}
      end

    %{
      explore: version && Stages.explore_stage_in(version),
      stages: stages,
      listed: for({id, _at} <- listed, do: id),
      confirm: for({id, at} <- listed, Access.can?(scope, :"work_item.confirm", at), do: id),
      approve: for({id, at} <- listed, Access.can?(scope, :"gate.approve", at), do: id)
    }
  end

  # The runs of the queue of the work items `ids` that have not ended, the newest first, by
  # the work item and the process row, nil for the taken-in one: each with when it started.
  defp active_runs(ids) do
    Repo.all(
      from d in DispatchRun,
        left_join: r in subquery(Run.registered()),
        on: r.dispatch_run_id == d.id,
        where: d.work_item_id in ^ids and d.state != :ended,
        order_by: [desc: d.take_in, desc: d.attempt],
        select: {d, r.started_at}
    )
    |> Enum.group_by(fn {run, _at} -> {run.work_item_id, run.work_item_process_id} end)
  end

  # The rows at a gate that waits for a change request to be accepted, or that the change
  # requests pass, by the row's id: the newest change request there with an address, one that
  # is not accepted yet before any other, nil for none.
  defp outside(live, process, runs) do
    at =
      for {work_item, rows, _status} <- live,
          %{stage_state: :at_gate} = row <- rows,
          run(work_item, row, runs) == nil,
          %{stage: stage, version: version} <- [process.stages[row.stage_id]],
          AcceptedGate.at?(version, stage),
          do: {row.id, work_item}

    passes = at |> Enum.map(&elem(&1, 1)) |> Enum.uniq_by(& &1.id) |> AcceptedGate.read_all()

    for {row, %{id: id}} <- at,
        {who, changes} when who != :person <- [passes[id]],
        into: %{} do
      changes = Enum.filter(changes, &is_binary(&1.url))
      {row, Enum.find(changes, List.first(changes), &(&1.state != :accepted))}
    end
  end

  # The name of the process of a start run, where a live work item is in no stage at the
  # start of its take in.
  defp start_name(workspace, live) do
    if Features.on?(:workflow_model) and
         Enum.any?(live, fn {work_item, rows, _status} -> start?(work_item, rows) end),
       do: Stages.start_entry(workspace)["name"]
  end

  # Whether the work item, taken in from a change request, is in no stage yet.
  defp start?(%{source_change_request_id: nil}, _rows), do: false

  defp start?(work_item, rows),
    do: match?(none when none in [nil, %{stage_id: nil}], place(work_item, rows))

  defp place(%{taken_in_work_item_process_id: id}, rows), do: Enum.find(rows, &(&1.id == id))

  defp run(%{id: id, taken_in_work_item_process_id: taken_in}, row, runs) do
    row_id = if row && row.id != taken_in, do: row.id
    List.first(Map.get(runs, {id, row_id}, []))
  end

  defp entry({work_item, rows, status}, scope, read) do
    place = place(work_item, rows)

    states = [
      {place, place_state(work_item, place, status, read)}
      | for(row <- rows, row != place, do: {row, row_state(work_item, row, read)})
    ]

    asks =
      for {row, state} <- states,
          act <- List.wrap(act(state)),
          do: ask(act, work_item, row, scope, read)

    outside =
      for {row, :outside} <- states,
          do: %{row: row, name: name(work_item, row, read), change: read.outside[row.id]}

    {place, state} =
      if(asks == [] and outside == [], do: List.keyfind(states, :running, 1)) || hd(states)

    {run, started_at} = run(work_item, place, read.runs) || {nil, nil}

    %{
      work_item: work_item,
      place: place,
      name: name(work_item, place, read),
      running: state == :running,
      outside: outside,
      run: run,
      started_at: started_at,
      asks: asks,
      paused: MapSet.member?(read.paused, work_item.id)
    }
  end

  # The state of the work item's place, as a stage has one: at Explore, and in no stage, that
  # of its runs, nil for a proposal that is approved.
  defp place_state(work_item, place, status, %{process: process} = read) do
    explore? =
      place == nil or process.explore == nil or place.stage_id in [nil, process.explore]

    cond do
      is_map_key(read.works, work_item.id) ->
        if run(work_item, place, read.runs), do: :running

      place && place.stage_state not in [nil, :running, :waiting_answers, :at_gate] ->
        stage_state(work_item, place, read)

      start?(work_item, List.wrap(place)) ->
        if status in [:queued, :running], do: :running, else: :escalated

      explore? ->
        explore_state(status)

      true ->
        stage_state(work_item, place, read)
    end
  end

  defp explore_state(status) when status in [:queued, :running], do: :running
  defp explore_state(:confirm), do: :at_gate
  defp explore_state(:questions), do: :waiting_answers
  defp explore_state(:shape), do: nil
  defp explore_state(_ended), do: :escalated

  defp row_state(_work_item, %{stage_state: :escalated} = row, read),
    do: if(Enum.any?(read.beside, fn {_id, shown} -> shown.row == row.id end), do: :escalated)

  defp row_state(work_item, row, read), do: stage_state(work_item, row, read)

  defp stage_state(work_item, %{stage_state: state} = row, read) do
    cond do
      state in [:running, :done] -> state
      match?(%{removed: true}, read.process.stages[row.stage_id]) -> :escalated
      state == :at_gate and run(work_item, row, read.runs) != nil -> :running
      state == :at_gate and is_map_key(read.outside, row.id) -> :outside
      true -> state
    end
  end

  defp act(:at_gate), do: :approve
  defp act(:waiting_answers), do: :answer
  defp act(:escalated), do: :decide
  defp act(state) when state in [:waiting_inputs, :waiting_workflow], do: :add
  defp act(_state), do: nil

  defp ask(act, work_item, row, scope, %{process: process} = read) do
    stage_id = row && row.stage_id

    reader =
      cond do
        stage_id not in process.listed -> work_item.owner_id == scope.user.id
        act == :approve and stage_id == process.explore -> stage_id in process.confirm
        true -> stage_id in process.approve
      end

    %{act: act, name: name(work_item, row, read), row: row, reader: reader}
  end

  defp name(work_item, row, %{process: process} = read) do
    cond do
      row && row.stage_id -> get_in(process.stages, [row.stage_id, :stage, "name"])
      start?(work_item, List.wrap(row)) -> read.start
      true -> get_in(process.stages, [process.explore, :stage, "name"])
    end
  end

  # holds/3 is what holds the waiting runs of `entries` at `now`, by the run's id, a run that
  # may start soon left out: no pool that serves `workspace` is ready or fits it, each key of
  # its model provider needs a sign-in or a new value (`Apiary.Runs.Waiting.starts_all/3`), or
  # each pool that fits it is silent: not heard from for as long as makes a run lost
  # (`Apiary.Runs.Liveness.heard_within?/3`). A work item that a member has waits for none.
  @doc false
  @spec holds(Workspace.t(), [entry], DateTime.t()) :: %{Ecto.UUID.t() => hold}
  def holds(%Workspace{} = workspace, entries, %DateTime{} = now) do
    waiting =
      for %{run: %{state: :waiting} = run, work_item: %{member_id: nil}} <- entries, do: run

    run_holds(workspace, waiting, now)
  end

  # run_holds/3 is `holds/3` of the waiting runs `waiting` of `workspace`, whose work items no
  # member has.
  @doc false
  @spec run_holds(Workspace.t(), [DispatchRun.t()], DateTime.t()) :: %{Ecto.UUID.t() => hold}
  def run_holds(_workspace, [], _now), do: %{}

  def run_holds(workspace, waiting, now) do
    if Apiary.Edition.machines_ready(workspace),
      do: holds_by_machine(workspace, waiting, now),
      else: Map.new(waiting, &{&1.id, :no_machine})
  end

  defp holds_by_machine(workspace, waiting, now) do
    pools = WorkspaceSetup.serving_pools(workspace)
    default = MachineTypes.default_type()
    seen = seen(pools)
    keys = Waiting.starts_all(Enum.map(waiting, & &1.id), now)

    for run <- waiting,
        hold = hold(MachineTypes.takers(pools, run, default), keys[run.id], seen, now),
        into: %{},
        do: {run.id, hold}
  end

  defp hold([], _key, _seen, _now), do: :no_machine

  defp hold(_takers, {why, provider, _key}, _seen, _now) when why in [:sign_in, :new_key],
    do: {:provider, provider, why}

  defp hold(takers, _key, seen, now) do
    unless Enum.any?(takers, &(seen[&1.id] && Liveness.heard_within?(seen[&1.id], nil, now))),
      do: {:silent, for(pool <- takers, do: %{node: pool, seen_at: seen[pool.id]})}
  end

  # When a machine of each of `pools` last called, by the pool's id.
  defp seen(pools) do
    Map.new(
      Repo.all(
        from i in Instance,
          where: i.node_id in ^Enum.map(pools, & &1.id),
          group_by: i.node_id,
          select: {i.node_id, max(i.last_seen_at)}
      )
    )
  end
end

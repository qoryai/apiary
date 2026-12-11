defmodule Apiary.Harnesses.WalkJob do
  # The harness walk of one explore run of the queue (`Apiary.Harnesses.Walk`), as the
  # instance, in the queue `harness`. `queue/2` writes the run's row of `run_harnesses`
  # (`Apiary.Harnesses.RunHarness`) in the transaction that queues the run
  # (`Apiary.Dispatches`), and the job where the run has a workflow
  # (`Apiary.Stacks.workflow_for/2`), or, with the workflow model, the workflow of its
  # stage entry (`Apiary.Stages.run_workflow/1`). A run with no workflow ends when it is
  # queued, `harness_unresolved`, with a failed row and no job: nothing is read for it,
  # and no claim takes it, as the run contract requires a workflow for every run of the
  # step `workflow`. Rows with origin `:none` are of runs queued before that: a claim
  # takes such a run with no harness members. A test work item's run gets a row
  # resolved with the built-in harness (`Apiary.Harnesses.Builtin`), origin `:builtin`,
  # and no job: the workspace's levels are not read for it, and no adapter is called.
  #
  # The job walks the run's harness while the row is pending and the run waits, and
  # writes the result on the row, the row held `FOR UPDATE`. A walk that failed ends the
  # run before it starts, `harness_unresolved` (`fail/3`); a claim takes no run whose walk
  # has not resolved (`Apiary.Dispatches.waiting_query/5`). A walk that timed out or
  # reached no adapter, or no public repository's host, is tried again after 10 seconds,
  # then after 30; after the third attempt it fails `adapter_unavailable`, or
  # `source_unreachable` for a host. A refusal is not tried again. A job that
  # raises is tried again, and on its last attempt it fails `walk_error` before it raises,
  # so its run ends and does not wait for ever. Run twice, the second finds the row no
  # longer pending and does nothing.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false
  use Apiary.Job,
    queue: :harness,
    max_attempts: 3,
    timeout: 120_000,
    unique: [
      period: :infinity,
      states: :incomplete,
      keys: [:organisation_id, :workspace_id, :dispatch_run_id]
    ]

  import Ecto.Query

  alias Apiary.{Dispatches, Repo, Stacks}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Calls
  alias Apiary.Dispatches.{Dispatch, DispatchRun, Settle}
  alias Apiary.Harnesses.{Builtin, RunHarness, Walk}
  alias Apiary.Organisations.Workspace
  alias Apiary.WorkItems.WorkItem

  require Logger

  @doc false
  # queue/2 writes the row of `run`, a run of the queue just inserted, and its job where
  # it has a workflow, inside the caller's transaction. A run with no workflow ends there,
  # before it starts, as a failed walk ends it, and its row is failed. `target` is the
  # work item's (`Apiary.Lingo.Domain.target/0`), nil for none, or `:test` for a test
  # work item's run. `{:ok, row}` or `{:error, reason}`.
  @spec queue(DispatchRun.t(), Apiary.Lingo.Domain.target() | nil | :test) ::
          {:ok, RunHarness.t()} | {:error, term}
  def queue(%DispatchRun{} = run, :test),
    do: Repo.insert(struct!(RunHarness, [dispatch_run_id: run.id] ++ Builtin.walked()))

  def queue(%DispatchRun{} = run, target) do
    workspace = Repo.get!(Workspace, run.workspace_id)

    case workflow(run, workspace, target) do
      {:none, cause} ->
        with {:ok, _row} <-
               Repo.insert(%RunHarness{dispatch_run_id: run.id, state: :pending}) do
          # Nothing is told here: the callers of the queue tell the workspace and the work
          # item once their transaction commits (`Apiary.Dispatches.insert_run/8`), so no
          # message reports an end before it commits, or an end that a rollback undid.
          _told = end_failed(run.id, no_workflow(cause), 0, DateTime.utc_now())
          {:ok, Repo.get_by!(RunHarness, dispatch_run_id: run.id)}
        end

      {:ok, workflow} ->
        with {:ok, row} <-
               Repo.insert(%RunHarness{
                 dispatch_run_id: run.id,
                 state: :pending,
                 workflow: workflow
               }),
             {:ok, _job} <-
               %{
                 "organisation_id" => run.organisation_id,
                 "workspace_id" => run.workspace_id,
                 "dispatch_run_id" => run.id
               }
               |> new()
               |> Oban.insert() do
          {:ok, row}
        end
    end
  end

  @doc false
  # queue_again/2 walks the harness of `run`, a run of the queue that waits, again, inside
  # the caller's transaction: its row is replaced, as `queue/2` writes it. A job that walks
  # the row it had writes nothing, and walks the new one (`perform/2`).
  @spec queue_again(DispatchRun.t(), Apiary.Lingo.Domain.target() | nil | :test) ::
          {:ok, RunHarness.t()} | {:error, term}
  def queue_again(%DispatchRun{id: id} = run, target) do
    Repo.delete_all(from h in RunHarness, where: h.dispatch_run_id == ^id)
    queue(run, target)
  end

  # Hand-over: with the workflow model, a run of a stage walks the harness for the
  # workflow its stage entry names (`Apiary.Stages.run_workflow/1`).
  defp workflow(run, workspace, target) do
    case Apiary.Stages.run_workflow(run) do
      nil -> Stacks.workflow_or_cause(workspace, target)
      workflow -> {:ok, workflow}
    end
  end

  # The failure of a run with no workflow: the code is why it has none
  # (`Apiary.Stacks.workflow_or_cause/2`), with no source, rule, adapter or call, and
  # `queue` set, so the log line states that the run ended at the queue.
  defp no_workflow(cause) do
    %{
      queue: true,
      failure: cause,
      source: nil,
      rule: nil,
      adapter: nil,
      adapter_id: nil,
      call_failure: nil
    }
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: 1}), do: 10
  def backoff(%Oban.Job{}), do: 30

  @impl Apiary.Job
  def perform(%Scope{} = scope, %Oban.Job{args: %{"dispatch_run_id" => id}} = job) do
    walk(scope, id, job)
  rescue
    exception ->
      if job.attempt >= job.max_attempts do
        failure = %{
          failure: :walk_error,
          source: nil,
          rule: nil,
          adapter: nil,
          adapter_id: nil,
          call_failure: nil
        }

        fail(id, Map.put(failure, :error, inspect(exception.__struct__)), job.attempt)
      end

      reraise exception, __STACKTRACE__
  end

  defp walk(scope, id, job) do
    case pending(id) do
      nil ->
        :ok

      {row, run, work_item} ->
        input = %{
          organisation: scope.organisation,
          workspace: scope.workspace,
          target: WorkItem.target(work_item),
          work_item: work_item,
          workflow: row.workflow,
          # Hand-over: with the workflow model, a run that `queue/2` gave its stage entry's
          # workflow (`Apiary.Stages.run_workflow/1`).
          stage_run?: Apiary.Stages.run_workflow(run) != nil
        }

        result =
          case Walk.run(input) do
            {:ok, walked} ->
              write(row, resolved(walked, job.attempt))

            {:failed, failure} ->
              fail(id, failure, job.attempt, row.id)

            {:retry, failure} when job.attempt >= job.max_attempts ->
              fail(id, failure, job.attempt, row.id)

            {:retry, _failure} ->
              write(row, attempts: job.attempt)
              {:error, :adapter_unavailable}
          end

        if replaced?(row), do: {:snooze, 1}, else: result
    end
  end

  # Whether the run's harness is to be walked again since `row` was read (`queue_again/2`).
  defp replaced?(%RunHarness{id: row_id, dispatch_run_id: id}) do
    Repo.exists?(
      from h in RunHarness,
        where: h.dispatch_run_id == ^id and h.state == :pending and h.id != ^row_id
    )
  end

  # The pending row of the run `id` while the run waits, the run, and its work item; nil
  # for none.
  defp pending(id) do
    Repo.one(
      from h in RunHarness,
        join: r in DispatchRun,
        on: r.id == h.dispatch_run_id,
        join: w in WorkItem,
        on: w.id == r.work_item_id,
        where: h.dispatch_run_id == ^id and h.state == :pending and r.state == :waiting,
        select: {h, r, w}
    )
    |> case do
      {row, run, work_item} -> {row, run, work_item}
      nil -> nil
    end
  end

  defp resolved(walked, attempt) do
    [
      state: :resolved,
      origin: walked.origin,
      access_level: walked.access_level,
      target_version: walked.target_version,
      document: walked.document,
      stack_id: walked.stack_id,
      ref_kind: Map.get(walked, :ref_kind),
      owner_organisation_id: walked.owner_organisation_id,
      harness_hidden: walked.harness_hidden,
      plan_type: walked.plan_type,
      workflow_levels: walked.workflow_levels,
      non_judging_workflows: walked.non_judging,
      pins: walked.pins,
      harness_links: walked.harness_links,
      attempts: attempt
    ]
  end

  defp failed(failure, attempt) do
    [
      state: :failed,
      failure: to_string(failure.failure),
      failed_source: failure.source,
      failure_rule: failure.rule,
      failure_adapter: failure.adapter,
      failure_adapter_id: failure.adapter_id,
      attempts: attempt
    ]
  end

  # `changes` on `row`, held `FOR UPDATE`, while it is pending; the workspace is told of a
  # walk that resolved.
  defp write(%RunHarness{id: row_id, dispatch_run_id: id}, changes) do
    Repo.transact(fn ->
      case pending_row(id, row_id) do
        nil -> {:ok, nil}
        row -> row |> Ecto.Changeset.change(changes) |> Repo.update()
      end
    end)
    |> case do
      {:ok, %RunHarness{state: :resolved, dispatch_run_id: run_id}} ->
        case Repo.one(from r in DispatchRun, where: r.id == ^run_id, select: r.workspace_id) do
          nil -> :ok
          workspace_id -> Dispatches.broadcast([workspace_id])
        end

      _pending_or_gone ->
        :ok
    end
  end

  # The walk failed: its row written failed and, while the run waits, the run ended
  # `harness_unresolved` with the outcome `error` and the failure code as `end_detail`,
  # with any stale dispatch of it (`run_ended`), and the call it stopped at
  # (`Apiary.Adapters.Calls.record_failure/3`), in one transaction that holds the run,
  # then the row, `FOR UPDATE`. The workspace and the work item are told once it commits.
  # With `row_id`, the id of the row walked, nothing is written where another took its place.
  defp fail(id, failure, attempt, row_id \\ nil) do
    now = DateTime.utc_now()

    Repo.transact(fn -> {:ok, end_failed(id, failure, attempt, now, row_id)} end)
    |> case do
      {:ok, told} -> Dispatches.broadcast(told)
    end
  end

  # The writes of `fail/3`, inside the caller's transaction: the workspace and the work
  # item to tell once it commits (`Apiary.Dispatches.broadcast/1`).
  defp end_failed(id, failure, attempt, now, row_id \\ nil) do
    # Hand-over: with the workflow model, the stage runner acts on the run's end
    # (`Apiary.Stages.run_ended_or_later/2`) and writes its work item, locked first,
    # before the run. Where the stage cannot read the questions, the run still ends here
    # and the stage sweep acts on its end later (`Apiary.Stages.sweep/3`).
    stages? = Apiary.Stages.on?()
    if stages?, do: Apiary.Stages.hold_work_item(id)
    run = Repo.one(from r in DispatchRun, where: r.id == ^id, lock: "FOR UPDATE")

    case {run, pending_row(id, row_id)} do
      {%DispatchRun{} = run, %RunHarness{} = row} ->
        {:ok, _row} = row |> Ecto.Changeset.change(failed(failure, attempt)) |> Repo.update()
        told = end_run(run, failure, now)
        staged = if stages?, do: Apiary.Stages.run_ended_or_later(id), else: []
        told ++ Enum.reject(staged, &(&1 in told))

      _gone ->
        []
    end
  end

  defp end_run(%DispatchRun{state: :waiting} = run, failure, now) do
    # One line in the instance's log, to which a text of why the run stopped points the
    # instance admin for a failure it has no description of (`Apiary.Stages.StopCause`).
    # shortcut: at the queue, the line is written inside the caller's transaction, so a
    # rollback leaves a line about an end that never committed. The queue functions of
    # `Apiary.Dispatches` return `{:ok, run}`, with no room for the line; move it after
    # the commit when their callers get what to tell from them.
    Logger.warning(
      if(failure[:queue],
        do: "a run with no workflow ended at the queue ",
        else: "a harness walk failed, so its run ended before it started "
      ) <>
        "end_cause=harness_unresolved failure=#{failure.failure} run_id=#{run.run_id} " <>
        "work_item=#{work_item_public_id(run)} adapter=#{failure[:adapter]}" <>
        if(failure[:error], do: " error=#{failure[:error]}", else: "")
    )

    {:ok, _run} =
      run
      |> Ecto.Changeset.change(
        state: :ended,
        end_cause: :harness_unresolved,
        end_detail: to_string(failure.failure),
        result_outcome: :error,
        updated_at: now
      )
      |> Repo.update()

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id == ^run.id,
          where: not is_nil(d.stale_at) and is_nil(d.ended_at)
        ),
        set: [ended_at: now, end_cause: :run_ended, updated_at: now]
      )

    _ended = Apiary.Dispatches.Queued.ended([run.id], now)

    if failure.call_failure, do: :ok = Calls.record_failure(Repo, run, failure.call_failure)

    [run.workspace_id | Settle.told(run.work_item_id)]
  end

  # A run that no longer waits keeps its end; only its row records the failure.
  defp end_run(%DispatchRun{workspace_id: workspace_id}, _failure, _now), do: [workspace_id]

  defp pending_row(id, row_id) do
    query =
      from h in RunHarness,
        where: h.dispatch_run_id == ^id and h.state == :pending,
        lock: "FOR UPDATE"

    Repo.one(if row_id, do: from(h in query, where: h.id == ^row_id), else: query)
  end

  defp work_item_public_id(%DispatchRun{work_item_id: nil}), do: nil

  defp work_item_public_id(%DispatchRun{work_item_id: id}),
    do: Repo.one(from w in WorkItem, where: w.id == ^id, select: w.public_id)
end

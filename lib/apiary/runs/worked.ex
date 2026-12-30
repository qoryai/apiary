defmodule Apiary.Runs.Worked do
  # Where the runs worked: which stage and which workflow. The Runs list's workflow filter
  # and the Overview's bars (`Apiary.Overview.work/3`) read the same rows, so a bar's segment
  # and the list it links to hold the same runs.
  @moduledoc false

  import Ecto.Query

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.SessionRecord

  @doc """
  sessions/1 is a row for each session record of the runs of `query`, bound as `:run`, and
  one row for a run with none: `run_id`, the `stage_id` and the `workflow` of the session,
  else those its run of the queue starts with, each nil for none, and for a test work item's
  run always its walk's `workflow` (`Apiary.Runs.ListFacts.workflow/1`); `list_entry_id` and
  `work_item_process_id` of its run of the queue; `dispatch_run_id`; the session's
  `session_number`, `started_at`, `ended_at`, the run's last sign of life for one with no end, and `cost_usd`.
  """
  @spec sessions(Ecto.Queryable.t()) :: Ecto.Query.t()
  def sessions(query) do
    from [run: r] in query,
      left_join: d in DispatchRun,
      on: d.id == r.dispatch_run_id,
      left_join: h in RunHarness,
      on: h.dispatch_run_id == d.id and h.state == :resolved,
      left_join: s in SessionRecord,
      on: s.run_id == r.id,
      select: %{
        run_id: r.id,
        dispatch_run_id: d.id,
        stage_id: coalesce(s.stage_id, d.stage_id),
        list_entry_id: d.list_entry_id,
        work_item_process_id: d.work_item_process_id,
        workflow:
          fragment(
            "CASE WHEN ? = 'builtin' THEN ? ELSE ? END",
            h.origin,
            h.workflow,
            coalesce(coalesce(s.workflow, d.workflow), h.workflow)
          ),
        session_number: s.session_number,
        started_at: s.started_at,
        ended_at: coalesce(s.ended_at, coalesce(r.exited_at, r.last_heartbeat_at)),
        cost_usd: s.cost_usd
      }
  end

  @doc "of_workflow/2 is the ids of the runs of `query` that ran, or are to run, `workflow`."
  @spec of_workflow(Ecto.Queryable.t(), String.t()) :: Ecto.Query.t()
  def of_workflow(query, workflow) do
    from s in subquery(sessions(query)), where: s.workflow == ^workflow, select: s.run_id
  end
end

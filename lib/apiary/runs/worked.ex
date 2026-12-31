defmodule Apiary.Runs.Worked do
  # Where the runs worked: which stage and which workflow. The Runs list's workflow filter
  # and the Overview's bars (`Apiary.Overview.work/3`) read the same rows, so a bar's segment
  # and the list it links to hold the same runs.
  @moduledoc false

  import Ecto.Query

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.{Run, SessionRecord}

  @doc """
  sessions/1 is a row for each session record of the runs of `query`, bound as `:run`; for a
  run that a member has or had, which has none, a row for each session it started
  (`Apiary.Stages.member_sessions/1`), with no cost; and one row for a run with neither:
  `run_id`, the `stage_id` and the `workflow` of the session, else those its run of the queue
  starts with, each nil for none, and for a test work item's run always its walk's
  `workflow` (`Apiary.Runs.ListFacts.workflow/1`); `list_entry_id` and
  `work_item_process_id` of its run of the queue; `dispatch_run_id`; the session's
  `session_number`, `started_at`, `ended_at`, the run's end or last sign of life for one with
  no end, and `cost_usd`.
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
      left_join: m in subquery(member_sessions()),
      on: m.dispatch_run_id == r.dispatch_run_id,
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
            coalesce(coalesce(coalesce(s.workflow, m.workflow), d.workflow), h.workflow)
          ),
        session_number: coalesce(s.session_number, m.sequence),
        started_at: coalesce(s.started_at, m.inserted_at),
        # A run that its member left has no exit, but its start and its duration.
        ended_at:
          fragment(
            """
            coalesce(?, CASE WHEN ? IS NOT NULL THEN ? END, ?, ?,
              CASE WHEN ? IS NOT NULL THEN ? + ? * interval '1 millisecond' END)
            """,
            s.ended_at,
            m.state,
            m.updated_at,
            r.exited_at,
            r.last_heartbeat_at,
            r.member_since,
            r.started_at,
            r.duration_ms
          ),
        cost_usd: s.cost_usd
      }
  end

  # The sessions that the runs that a member has or had started. The join to those runs, few of
  # all, keeps the sessions of the machines' runs unread.
  defp member_sessions do
    from s in Apiary.Stages.started_rows(),
      join: r in Run,
      on: r.dispatch_run_id == s.dispatch_run_id and not is_nil(r.member_since)
  end

  @doc "of_workflow/2 is the ids of the runs of `query` that ran, or are to run, `workflow`."
  @spec of_workflow(Ecto.Queryable.t(), String.t()) :: Ecto.Query.t()
  def of_workflow(query, workflow) do
    from s in subquery(sessions(query)), where: s.workflow == ^workflow, select: s.run_id
  end
end

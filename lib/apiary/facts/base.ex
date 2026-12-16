defmodule Apiary.Facts.Base do
  # Whether the base of a work item's change request is red, and the runs of the queue
  # that wait while it is.
  #
  # The base is red for a run while an adapter's `change.base_failed` record is open on a
  # collection that has one of the run's change requests (`change_requests/0`), the one
  # that a member named for it included (`dispatch_runs.named_change_request_id`): the
  # same organisation, adapter and ref, and the collection live, as the event that clears
  # the record reaches a live one alone.
  #
  # A run is held (`held/0`) while its base is red, where it is the start of a process of a
  # `qory.process/v2` file that an `event` starts (`dispatch_runs.list_entry_id`), and no
  # member asked for changes at its stage since it was queued: such a run reads the
  # member's note. A claim passes over a held run. A run of a stage, and of a process that
  # feedback starts, is not held.
  # Held or not, a run with access `write` on a red base holds its base merge, whatever
  # started it (`Apiary.Stages.session_flags/2`).
  #
  # Each query is of a run of the queue that the query around it binds `:run`.
  @moduledoc false

  import Ecto.Query

  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Processes.Version
  alias Apiary.Repo
  alias Apiary.Stages.GateDecision

  @base_failed "change.base_failed"

  # The change requests whose base a run starts on: the open ones that a run of its work
  # item opened, and the open one of the run's organisation that a member named for the
  # run, which no run opened.
  defp change_requests do
    from c in ChangeRequest,
      as: :change_request,
      where:
        (c.work_item_id == parent_as(:run).work_item_id and c.origin == :run) or
          (c.id == parent_as(:run).named_change_request_id and c.origin == :seen and
             c.organisation_id == parent_as(:run).organisation_id),
      where: c.state == :open
  end

  # The collections whose base is red for the run.
  defp red do
    here =
      from [change_request: c] in change_requests(),
        where: c.organisation_id == parent_as(:collection).organisation_id,
        where: c.adapter_id == parent_as(:collection).adapter_id,
        where: c.collection == parent_as(:collection).external_ref,
        select: 1

    from f in Fact,
      join: p in Collection,
      as: :collection,
      on: p.id == f.collection_id,
      where: f.kind == @base_failed and f.state == :open,
      where: is_nil(p.ended_at) and exists(here),
      select: %{title: p.title}
  end

  # The process of the run (`list_entry_id`) has an `event` start in the workspace's
  # current `qory.process/v2` version, as a process that starts besides at take in
  # (`Apiary.Processes.start_entries/1`).
  defp event_process do
    from v in Version,
      where: v.workspace_id == parent_as(:run).workspace_id and v.status == :current,
      where:
        fragment(
          """
          EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(? -> 'processes', '[]')) p
            WHERE p->>'id' = ? AND p->'start'->>'event' IS NOT NULL)
          """,
          v.document,
          parent_as(:run).list_entry_id
        ),
      select: 1
  end

  defp note do
    from d in GateDecision,
      where: d.work_item_id == parent_as(:run).work_item_id,
      where: d.stage_id == parent_as(:run).stage_id and d.kind == :request_changes,
      where: d.inserted_at > parent_as(:run).queued_at,
      select: 1
  end

  defp for_event,
    do: dynamic([run: r], not is_nil(r.list_entry_id) and exists(event_process()))

  @doc """
  The condition that the run bound `:run` is held. A run of the queue names its process
  (`list_entry_id`) only where it is the start of a process, so the rest is read for such
  a run alone.
  """
  @spec held() :: Ecto.Query.dynamic_expr()
  def held, do: dynamic([run: _r], ^for_event() and exists(red()) and not exists(note()))

  @doc "The condition that the run bound `:run` is not held."
  @spec not_held() :: Ecto.Query.dynamic_expr()
  def not_held, do: dynamic([run: _r], not (^held()))

  @doc "Whether the run of the queue is held, read without a lock."
  @spec held?(DispatchRun.t()) :: boolean
  def held?(%DispatchRun{} = run), do: Repo.exists?(from r in one(run), where: ^held())

  @doc "Whether the base is red for the run of the queue."
  @spec red?(DispatchRun.t()) :: boolean
  def red?(%DispatchRun{} = run), do: Repo.exists?(from r in one(run), where: exists(red()))

  @doc """
  Whether the run of the queue is the start of a process that an `event` starts: on a red
  base, a claim keeps the base out of the run
  (`Apiary.Stages.session_flags/2`).
  """
  @spec event?(DispatchRun.t()) :: boolean
  def event?(%DispatchRun{list_entry_id: nil}), do: false

  def event?(%DispatchRun{} = run),
    do: Repo.exists?(from r in one(run), where: ^for_event())

  @doc """
  The title of the collection whose base the held run waits for, the first by its title;
  nil for a run that is not held.
  """
  @spec holds(DispatchRun.t()) :: String.t() | nil
  def holds(%DispatchRun{list_entry_id: nil}), do: nil

  def holds(%DispatchRun{} = run) do
    first = from [collection: p] in red(), order_by: [p.title, p.id], limit: 1

    Repo.one(
      from r in one(run),
        inner_lateral_join: p in subquery(first),
        on: true,
        where: ^held(),
        select: p.title
    )
  end

  defp one(%DispatchRun{id: id}), do: from(r in DispatchRun, as: :run, where: r.id == ^id)
end

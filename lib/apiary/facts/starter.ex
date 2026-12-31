defmodule Apiary.Facts.Starter do
  # The runs that the facts of a work item start (`Apiary.Stages.queue_fact_run/3`): a run
  # of each process of a `qory.process/v2` file whose start the fact matches
  # (`Apiary.Facts.Reader`), with what started it (`Apiary.Stages.cause/0`). A
  # fact with no entry starts none, such as a `change.base_failed` or a
  # `change.review_commented`. A refusal is no error: the work
  # item ended, a run of it goes on and reads the fact, or it waits for a person. Of a
  # `qory.process/v2` file, only a run of the fact's process reads it: a fact of another
  # process starts a run whatever other run goes on. A fact that opened after a fault
  # stopped its process lets that process go on; one whose process waits for a person's
  # answer waits with it. Failed checks start none while the work item is back at a stage to
  # change the work they checked (`Apiary.Stages.checks_held?/1`): the ones still open once
  # that stage pushed start as always. A red
  # base (`Apiary.Facts.Base`) refuses nothing: the run waits in the queue. The records of
  # a change request that a work item only links start none, for any work item that links
  # it: they are facts inside a run that a member named it for alone.
  #
  # Such a run keeps the record that started it (`fact`, in `dispatch_runs.started_by`).
  # It ends, `superseded`, where that record is open no more and the run still waits for a
  # machine (`cleared/1`), unless another open fact of its process, in its target, is left
  # for it. A run that a claim took goes on, and so does one that continues a paused run.
  # A waiting run that a claim holds at that moment, and passes over, ends at the next
  # event that changes a record of the change request.
  # A run with no such record goes on too: one for a member's start, a note, another
  # process's result, or a conflict that a session's request found.
  #
  # A run starts in these places, each in the caller's transaction, which holds the work
  # item `FOR UPDATE`:
  #
  #   * `opened/3`, where an adapter's event opens a record (`Apiary.Facts.report/2`). It
  #     comes last: the queue takes the number of the run from its workspace's counter.
  #   * `run_ended/1`, where a run of the work item ended (`Apiary.Stages.run_ended/1`):
  #     the oldest fact still open and not handled starts one. A run that a member
  #     cancelled starts none. Neither does a fact for which a run already started while
  #     it was open, whether or not that run is the one that ended: without this, a run
  #     that fails would start again and again, or two would start each other. A fact that
  #     opened after such a run started does start one. A run whose `event` sessions a
  #     red base held (`dispatch_runs.held_by_base`) does not count as such a run.
  #   * `row_ended/1`, where a row of a process other than the taken-in one ended, as
  #     `run_ended/1` does: a start of that process waits while its row goes on.
  #   * `base_cleared/1`, where an adapter's `cleared` event clears a `change.base_failed`
  #     record of a collection (`Apiary.Facts.report/2`): each live work item with an open
  #     change request there that a run opened, as `opened/3` does for an open record of
  #     it. That transaction holds the collection's record; then every such work item,
  #     `FOR UPDATE` in one query in the order of their ids, before the first run takes
  #     the workspace's counter of run numbers.
  #   * `taken_over/1`, where a member takes the work item over from a machine
  #     (`Apiary.Dispatches.MemberRun`): the cancelled run starts none at its end, so the
  #     run that takes its place is queued with the cancel, and waits for the member.
  @moduledoc false

  import Ecto.Query

  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.{Comments, Fact, Reader}
  alias Apiary.{Processes, Repo}
  alias Apiary.Runs.{Cancel, Run}
  alias Apiary.Stages
  alias Apiary.WorkItems.WorkItem

  # The ends of a run that never started: it was taken out of the queue.
  @taken_out [:closed, :undone, :released, :superseded]

  @doc """
  Starts a run for the open record of `kind` and `key` of the change request
  `change_request_id`, of the work item `work_item_id`, where one starts.
  """
  @spec opened(Ecto.UUID.t() | nil, Ecto.UUID.t(), {kind :: String.t(), key :: String.t()}) ::
          :ok
  def opened(nil, _change_request_id, _kind_and_key), do: :ok

  def opened(work_item_id, change_request_id, {kind, key}) do
    if Stages.on?() do
      work_item = Stages.at_row(Repo.get!(WorkItem, work_item_id))

      id =
        Repo.one(
          from f in Fact,
            where: f.change_request_id == ^change_request_id,
            where: f.kind == ^kind and f.key == ^key,
            select: f.id
        )

      for(fact <- facts(work_item), fact.id == id, do: {fact, target(work_item, fact)})
      |> start(work_item)
    end

    :ok
  end

  @doc """
  Ends each run that a record of `change_request`'s work item started, where the record is
  open no more, the run still waits for a machine and no other open fact is left for it
  (the module's comment): the ids of the workspaces whose queue changed. The work item is
  the one of the run that opened the change request, or the one taken in from it, which
  the caller holds.
  """
  @spec cleared(ChangeRequest.t()) :: [Ecto.UUID.t()]
  def cleared(%ChangeRequest{} = change_request) do
    with true <- Stages.on?(),
         %WorkItem{} = work_item <- Stages.at_row(work_item_of(change_request)),
         [_ | _] = runs <- unfounded(work_item) do
      open = for fact <- facts(work_item), do: {fact.entry_id, target(work_item, fact)}

      ids =
        for run <- runs,
            not Enum.any?(open, fn {entry_id, target} ->
              entry_id == run.list_entry_id and target in [nil, run.target_id]
            end),
            do: run.id

      if Stages.end_fact_runs(work_item, ids), do: [work_item.workspace_id], else: []
    else
      _none -> []
    end
  end

  # A work item taken in from the change request since the caller held it is passed over
  # where another transaction holds it: no run of it waits yet.
  defp work_item_of(%ChangeRequest{origin: :seen, id: id}) do
    Repo.one(
      from w in WorkItem,
        where: w.source_change_request_id == ^id,
        lock: "FOR UPDATE SKIP LOCKED"
    )
  end

  defp work_item_of(%ChangeRequest{work_item_id: id}), do: Repo.get(WorkItem, id)

  # The runs of the work item that wait for a machine and that a record started which is
  # open no more, or whose change request is not.
  defp unfounded(%WorkItem{id: id} = work_item) do
    open =
      from f in Fact,
        join: c in subquery(Reader.owned(work_item)),
        on: c.id == f.change_request_id,
        where: f.state == :open,
        select: fragment("?::text", f.id)

    Repo.all(
      from d in DispatchRun,
        where: d.work_item_id == ^id and d.state == :waiting,
        where: not is_nil(d.list_entry_id) and is_nil(d.continues_id),
        where: not is_nil(fragment("?->>'fact'", d.started_by)),
        where: fragment("?->>'fact'", d.started_by) not in subquery(open)
    )
  end

  @doc """
  Starts a run for each work item with an open change request, that a run opened, in the
  collection `collection_id`, for its oldest `event` record open and not handled, where
  one starts.
  """
  @spec base_cleared(Ecto.UUID.t()) :: :ok
  def base_cleared(collection_id) do
    if Stages.on?() do
      ids = Enum.map(on_base(collection_id), & &1.id)

      # Every work item is held before the first run takes the workspace's counter.
      work_items =
        Repo.all(from w in WorkItem, where: w.id in ^ids, order_by: w.id, lock: "FOR UPDATE")
        |> Stages.at_row()

      for work_item <- work_items,
          do:
            for(fact <- facts(work_item), event?(fact), do: {fact, target(work_item, fact)})
            |> start(work_item)
    end

    :ok
  end

  # on_base/1 is the work items with an open change request, that a run opened, in the
  # collection, read without a lock.
  @doc false
  @spec on_base(Ecto.UUID.t()) :: [WorkItem.t()]
  def on_base(collection_id) do
    collection = Repo.get!(Collection, collection_id)

    ids =
      from c in ChangeRequest,
        where: c.organisation_id == ^collection.organisation_id,
        where: c.adapter_id == ^collection.adapter_id,
        where: c.collection == ^collection.external_ref,
        where: c.origin == :run and c.state == :open,
        select: c.work_item_id

    Repo.all(from w in WorkItem, where: w.id in subquery(ids), order_by: w.id)
  end

  defp event?(%{entry: %{"when" => %{"event" => _kind}}}), do: true
  defp event?(_fact), do: false

  @doc """
  Starts a run for a fact that the ended run `run` left open and not handled, where one
  starts: `{:ok, run}`, or `:none`.
  """
  @spec run_ended(DispatchRun.t()) :: {:ok, DispatchRun.t()} | :none
  def run_ended(%DispatchRun{end_cause: cause}) when cause in @taken_out, do: :none

  # A run whose outcome is not stored yet has its end read again once it is.
  def run_ended(%DispatchRun{end_cause: :run_ended, result_outcome: nil}), do: :none

  def run_ended(%DispatchRun{work_item_id: id, take_in: take_in} = run) do
    work_item = Stages.at_row(Repo.get!(WorkItem, id))

    with true <- work_item.take_in == take_in,
         [_ | _] = facts <- facts(work_item),
         false <- Cancel.dispatch_run_cancelled?(run) do
      work_item |> untried(facts) |> start(work_item)
    else
      _none -> :none
    end
  end

  @doc """
  Starts a run for a fact of the work item `id` left open and not handled, where one
  starts, once a row of a process other than the taken-in one ended: a start of that
  process waits while its row goes on (`Apiary.Stages`). `{:ok, run}`, or `:none`.
  """
  @spec row_ended(Ecto.UUID.t()) :: {:ok, DispatchRun.t()} | :none
  def row_ended(id) when is_binary(id) do
    work_item = Stages.at_row(Repo.get!(WorkItem, id))

    case facts(work_item) do
      [] ->
        :none

      facts ->
        work_item |> untried(facts) |> start(work_item)
    end
  end

  # taken_over/1 queues the run that takes the place of `run`, a run of a process that
  # starts besides at take in, which a member's take over cancelled in the caller's
  # transaction: for the same start, in the same target, with the same change request and
  # the comments that went with `run`. For an adapter's record (`started_by` has its
  # `fact`), only where one is still open and not handled for the process in that target;
  # a conflict that a session found has none. For a start run
  # (`Apiary.Stages.start_run/3`), the take in's start run again, in the same process
  # version, while the work item is in no stage: once the run picked one, its stage goes
  # on. The caller holds the table of machine types, as `start_run/3` needs. A run whose
  # place another has already queues none, nor does a run of any other kind.
  @doc false
  @spec taken_over(DispatchRun.t()) :: :ok
  def taken_over(%DispatchRun{list_entry_id: id, work_item_process_id: nil} = run)
      when is_binary(id) do
    work_item = Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

    cond do
      Stages.start_run?(run) and work_item.stage_id == nil ->
        version = Processes.get_version!(run.process_version_id)
        _started = Stages.start_run(work_item.id, run.take_in, version)

      Stages.start_run?(run) ->
        :ok

      not match?(%{"fact" => _id}, run.started_by) or open_for?(work_item, run) ->
        opts = [
          cause: {run.trigger, run.started_by},
          target: run.target_id,
          named: run.named_change_request_id
        ]

        with {:ok, next} <- Stages.queue_fact_run(work_item, id, opts) do
          :ok = Stages.row_goes_on!(run, next)
          Comments.go_on(run, next)
        end

      true ->
        :ok
    end

    :ok
  end

  def taken_over(%DispatchRun{}), do: :ok

  defp open_for?(work_item, run) do
    Enum.any?(facts(work_item), fn fact ->
      fact.entry_id == run.list_entry_id and target(work_item, fact) in [nil, run.target_id]
    end)
  end

  # Each of `facts` with its target (`target/2`) for which no run of its entry started
  # while it was open, in that target for an adapter's record (`tried?/4`).
  defp untried(work_item, facts) do
    started = started(work_item)

    facts
    |> Enum.map(&{&1, target(work_item, &1)})
    |> Enum.reject(fn {fact, target} ->
      tried?(fact, Stages.fact_run_entry(work_item, fact.entry_id), target, started)
    end)
  end

  defp facts(work_item) do
    for %{entry_id: id, handled_on: nil} = fact <- Reader.open(work_item),
        is_binary(id),
        do: fact
  end

  # Each fact tries to start its run, as one event starts each process whose start it
  # matches; while a run that reads it goes on, it waits for that run and its end. The run
  # of an adapter's record runs in the target of its change request (`target/2`).
  defp start(facts, work_item) do
    {checks, others} = Enum.split_with(facts, &match?({%{kind: "change.checks_failed"}, _}, &1))
    facts = if checks != [] and Stages.checks_held?(work_item), do: others, else: facts

    Enum.reduce(facts, :none, fn {fact, target}, started ->
      opts = [cause: cause(fact), target: target, since: since(fact)]

      case Stages.queue_fact_run(work_item, fact.entry_id, opts) do
        {:ok, run} when started == :none -> {:ok, run}
        _queued_or_refused -> started
      end
    end)
  end

  # When a fact opened that lets a stopped process go on
  # (`Apiary.Stages.queue_fact_run/3`): nil for a start by another process's run, which
  # waits on the row. That run, queued again, would start it again each time it fails.
  defp since(%{kind: "process.start"}), do: nil
  defp since(fact), do: fact.opened_at

  # The target of the change request of an adapter's record
  # (`Apiary.Stages.change_request_target/2`); for a start by another process's run, the
  # target of that run; nil for a member's start and for feedback, which have none: their
  # run runs in the work item's first target.
  defp target(_work_item, %{kind: "process.start", started_by: %{"run" => run_id}})
       when is_binary(run_id),
       do: Repo.one(from d in DispatchRun, where: d.run_id == ^run_id, select: d.target_id)

  defp target(work_item, %{id: id}) when is_binary(id) do
    change_request_id =
      Repo.one(from f in Fact, where: f.id == ^id, select: f.change_request_id)

    change_request_id && Stages.change_request_target(work_item, change_request_id)
  end

  defp target(_work_item, _fact), do: nil

  # What started the process of a fact's run, as its documents have it, but for the id of
  # an adapter's record (`cleared/1`), which they leave out.
  defp cause(%{kind: "feedback"}), do: {:feedback, nil}
  defp cause(%{kind: "member.start"}), do: {:member, nil}
  defp cause(%{kind: "process.start"} = fact), do: {:process, fact[:started_by]}
  defp cause(%{kind: kind, id: id}), do: {:event, %{"event" => kind, "fact" => id}}

  # Whether a run started for the fact's entry, `entry_id` as a run has it, while the fact
  # was open: in `target`, the target of its change request, for an adapter's record, and
  # in any target for a fact with none.
  defp tried?(fact, entry_id, target, started) do
    Enum.any?(started, fn {id, target_id, at} ->
      id == entry_id and (is_nil(target) or target_id == target) and
        DateTime.compare(fact.opened_at, at) != :gt
    end)
  end

  # The runs of a process that starts besides at take in, in the work item's take in, that
  # ended, each `{process id, target id, when it started}`: when a claim registered it or a
  # member took it, or when it ended for one that ended before either.
  defp started(%WorkItem{id: id, take_in: take_in}) do
    rows =
      Repo.all(
        from d in DispatchRun,
          left_join: r in Run,
          on: r.dispatch_run_id == d.id,
          where: d.work_item_id == ^id and d.take_in == ^take_in,
          where: d.state == :ended and not is_nil(d.list_entry_id),
          where: d.end_cause not in @taken_out and not d.held_by_base,
          group_by: d.id,
          select:
            {d.list_entry_id, d.target_id,
             type(max(coalesce(r.registered_at, r.member_since)), :utc_datetime_usec),
             d.updated_at}
      )

    for {entry_id, target_id, started_at, ended_at} <- rows,
        do: {entry_id, target_id, started_at || ended_at}
  end
end

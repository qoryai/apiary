defmodule Apiary.Facts.Reader do
  # The open facts of a work item that are stored outside a run, as the answer order of a
  # shared run takes them (`t:Apiary.Stages.Order.fact/0`).
  #
  # ## The two sources
  #
  #   * The adapter's records (`Apiary.Facts.Fact`) on the work item's change requests
  #     (`owned/1`): an open record of an open change request that a run opened (`origin`
  #     `run`), or that the work item was taken in from. A `cleared` record is not open,
  #     and the records of an accepted or closed change request are not listed. A record
  #     about the work item alone, or about a place, is not listed either. For a run with
  #     a target, only the records of the change requests whose runs run in that target
  #     (`Apiary.Stages.change_request_target/2`). For a run that
  #     a member named a change request for (`dispatch_runs.named_change_request_id`), the
  #     open records of that change request too, while it is open: inside that run alone.
  #     Outside that run, the records of a change request that a work item only links
  #     start nothing (`Apiary.Facts.Starter`).
  #   * A member's open feedback: one fact of kind `feedback`, with no key, when the
  #     caller says the work item has feedback that no run handled (`feedback: true`). The
  #     caller knows it from the conditions of the work item's stage (`Apiary.Stages`).
  #   * A member's open starts of entries from the work item's "..." menu
  #     (`Apiary.Facts.MemberStart`): records of kind `member.start` on the work item
  #     alone, keyed by the entry's id.
  #
  # Never in the result: a `change.base_failed` record, which is about the base and starts
  # nothing, a `change.checks_passed` record, which starts nothing either, and a
  # `change.review_commented` record, which is a member's comment and reaches a run as
  # feedback. The facts of a run, such as qory's `conflicted`, are not
  # stored and come from the run's request.
  #
  # ## The entry of a fact
  #
  # A record or feedback is a fact for each entry in force (`Apiary.Stages.entries_in_force/2`)
  # whose `when` names it: `%{"event" => kind}` for a record, and `%{"feedback" => "new"}`
  # for feedback. The entries are the processes of a v2 process file that a start runs
  # (`Apiary.Processes.start_entries/1`).
  # A fact that no entry names has no entry. A start of a member or of another process's
  # result matches the entry with a workflow whose id is its key, and no other.
  #
  # ## `handled_on`
  #
  # When a session of the fact's entry handled its record (`handled_by`), else the
  # record's `handled_at`; nil while none did. Feedback that is handled is no fact, so its
  # `handled_on` is nil.
  #
  # ## The failed checks of a record
  #
  # No fact has them: `failed_checks/1` reads them, for the answer that hands them to a run
  # (`ApiaryWeb.Contract.RunApi.Wire`).
  #
  # ## The checks of a change request
  #
  # `change_requests/2` is the open change requests of the work item with their checks, from
  # the open records of the kinds on checks. The key of such a record is the version of the
  # change request that the checks ran on. Qory Apiary does not know a change request's
  # newest version, and records of two versions can be open at once, as an adapter's
  # `cleared` can come late or never. The version here is the key of the newest record by the
  # event's time, and the records of any other key count for nothing. So an event of an older
  # version never makes a newer one passed, and a reader compares the version with its
  # commit.
  @moduledoc false

  import Ecto.Query

  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.{Fact, MemberStart}
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.WorkItems.WorkItem

  @typedoc """
  An open fact of a work item. `id` is the id of the stored record, nil for feedback.
  `summary` is the adapter's line, `reported_at` the time of the adapter's event and
  `opened_at` when Qory Apiary kept it, both nil for feedback, and `label` the label of
  the kind in the adapter's `event_kinds`, nil where the adapter lists no such kind, or
  is gone. `entry` is the process the fact matches, as `Apiary.Processes.start_entries/1`
  gives it, and `entry_id` its id; both are nil when no process names the fact. `handled_on` is when a session handled the record.
  """
  @type fact :: %{
          id: Ecto.UUID.t() | nil,
          kind: String.t(),
          key: String.t() | nil,
          summary: String.t() | nil,
          reported_at: DateTime.t() | nil,
          opened_at: DateTime.t() | nil,
          label: String.t() | nil,
          entry: Apiary.Stages.Order.entry() | nil,
          entry_id: String.t() | nil,
          handled_on: DateTime.t() | nil
        }

  @typedoc """
  An open change request with its checks. `ref` is nil until the adapter reported it.
  `version` is what the checks ran on, nil with the state `unknown`. `items` is every check
  with the state `passed`, the failed ones that the adapter listed with `failed`, and none
  with another state.
  """
  @type change_request :: %{
          collection: String.t(),
          ref: String.t() | nil,
          checks: %{
            version: String.t() | nil,
            state: String.t(),
            items: [%{name: String.t(), state: String.t()}]
          }
        }

  @feedback "feedback"
  @left_out ~w(change.base_failed change.review_commented change.checks_passed)

  # The state that an open record of each kind on checks gives. Of one version, the first
  # here wins, so checks that run or failed are never passed.
  @check_states [
    {"change.checks_failed", "failed"},
    {"change.checks_running", "running"},
    {"change.checks_passed", "passed"}
  ]
  @check_kinds Enum.map(@check_states, &elem(&1, 0))

  @doc """
  The open facts of `work_item` that are stored outside a run: the adapter's open records
  on its open change requests, those in the target of `opts[:run]` alone where it has
  one, and on the change request that `opts[:run]` names (none when left out), oldest
  first, then the members' starts, oldest first, then the member's
  feedback when `opts[:feedback]` is true (false when left out).
  """
  @spec open(WorkItem.t(), run: DispatchRun.t() | nil, feedback: boolean) :: [fact]
  def open(%WorkItem{} = work_item, opts \\ []) do
    mine = in_target(work_item, opts[:run])

    of =
      case opts[:run] do
        %DispatchRun{named_change_request_id: named} when is_binary(named) ->
          dynamic([f], ^mine or ^named_row(work_item, named))

        _none ->
          mine
      end

    read(work_item, dynamic([f], ^of or ^MemberStart.open_of(work_item.id)), opts[:feedback])
  end

  @doc """
  The open records of the change request `change_request_id`, as `open/2` lists them for
  a run that names it, oldest first; none for a change request that is not open.
  """
  @spec named(WorkItem.t(), Ecto.UUID.t()) :: [fact]
  def named(%WorkItem{} = work_item, change_request_id) when is_binary(change_request_id),
    do: read(work_item, named_row(work_item, change_request_id), false)

  @doc """
  owned/1 is the query of the open change requests of `work_item` whose records start its
  processes that start besides at take in: each that a run of it opened, and the one it
  was taken in from. A change request only linked to it is not one.
  """
  @spec owned(WorkItem.t()) :: Ecto.Query.t()
  def owned(%WorkItem{id: id, source_change_request_id: source}) do
    mine = dynamic([c], c.work_item_id == ^id and c.origin == :run)
    mine = if source, do: dynamic([c], ^mine or c.id == ^source), else: mine
    from c in ChangeRequest, where: ^mine, where: c.state == :open
  end

  @doc """
  The failed checks of each of the records `ids`, by the record's id, each check a map with
  `name` and, where the adapter sent one, `log`. A record without failed checks has no
  entry. The logs are text from outside: hand them to a run alone, and log none of them.
  """
  @spec failed_checks([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [%{String.t() => String.t()}]}
  def failed_checks([]), do: %{}

  def failed_checks(ids) do
    from(f in Fact,
      where: f.id in ^ids and not is_nil(f.failed_checks),
      select: {f.id, f.failed_checks}
    )
    |> Repo.all(log: false)
    |> Map.new()
  end

  @doc """
  The open change requests of `work_item` with their checks, the first opened first: those
  of `owned/1`, and the one that `run` names.
  """
  @spec change_requests(WorkItem.t(), DispatchRun.t() | nil) :: [change_request]
  def change_requests(%WorkItem{} = work_item, run) do
    ids = owned(work_item) |> select([c], c.id) |> with_named(work_item, run)

    rows =
      Repo.all(
        from c in ChangeRequest,
          where: c.id in subquery(ids),
          order_by: [asc: c.opened_at, asc: c.id],
          select: map(c, [:id, :collection, :external_ref])
      )

    records = check_records(Enum.map(rows, & &1.id))

    for row <- rows do
      %{
        collection: row.collection,
        ref: row.external_ref,
        checks: checks(Map.get(records, row.id, []))
      }
    end
  end

  defp with_named(ids, work_item, %DispatchRun{named_change_request_id: id}) when is_binary(id),
    do: union(ids, ^named_id(work_item, id))

  defp with_named(ids, _work_item, _run), do: ids

  # The open records of the kinds on checks of each change request, the newest first. Of the
  # failed checks the names alone are read, not the logs.
  defp check_records([]), do: %{}

  defp check_records(ids) do
    from(f in Fact,
      where: f.change_request_id in ^ids and f.state == :open and f.kind in @check_kinds,
      order_by: [desc: f.reported_at, desc: f.updated_at, desc: f.id],
      select: %{
        change_request_id: f.change_request_id,
        kind: f.kind,
        key: f.key,
        checks: f.checks,
        failed: fragment("jsonb_path_query_array(?, '$[*].name')", f.failed_checks)
      }
    )
    |> Repo.all()
    |> Enum.group_by(& &1.change_request_id)
  end

  defp checks([]), do: %{version: nil, state: "unknown", items: []}

  defp checks([%{key: version} | _older] = records) do
    of_version = for %{key: ^version} = record <- records, into: %{}, do: {record.kind, record}

    Enum.find_value(@check_states, fn {kind, state} ->
      with %{} = record <- of_version[kind],
           do: %{version: version, state: state, items: items(record, state)}
    end)
  end

  defp items(%{failed: names}, "failed" = state),
    do: for(name <- names || [], do: %{name: name, state: state})

  defp items(%{checks: checks}, _state),
    do: for(%{"name" => name, "state" => state} <- checks || [], do: %{name: name, state: state})

  # The records of the work item's change requests (`owned/1`) whose runs run in the
  # target of `run`; of all of them for a run with no target, and for no run.
  defp in_target(work_item, %DispatchRun{target_id: target_id}) when is_binary(target_id) do
    ids =
      for id <- Repo.all(from c in owned(work_item), select: c.id),
          Apiary.Stages.change_request_target(work_item, id) == target_id,
          do: id

    dynamic([f], f.change_request_id in ^ids)
  end

  defp in_target(work_item, _run) do
    owned = from c in owned(work_item), select: c.id
    dynamic([f], f.change_request_id in subquery(owned))
  end

  defp named_row(work_item, id),
    do: dynamic([f], f.change_request_id in subquery(named_id(work_item, id)))

  # The id of the open change request `id` that a run of `work_item` names, which no run
  # opened, of the work item's organisation; no row for another.
  defp named_id(%WorkItem{organisation_id: organisation_id}, id) do
    from c in ChangeRequest,
      where: c.id == ^id and c.origin == :seen and c.state == :open,
      where: c.organisation_id == ^organisation_id,
      select: c.id
  end

  defp read(work_item, of, feedback?) do
    {starts, rows} = Enum.split_with(rows(of), &start?/1)

    # No open fact, the usual case: the list is not read.
    if rows == [] and starts == [] and feedback? != true do
      []
    else
      workspace = Repo.preload(work_item, :workspace).workspace
      entries = Apiary.Stages.entries_in_force(workspace, work_item)

      records(rows, entries) ++
        starts(starts, workspace) ++ feedback(feedback?, entries)
    end
  end

  defp start?({%Fact{kind: kind, change_request_id: nil}, _event_kinds}),
    do: kind in MemberStart.kinds()

  defp start?(_record), do: false

  defp starts([], _workspace), do: []

  defp starts(rows, workspace) do
    newest =
      for %{"workflow" => name} = entry when is_binary(name) <-
            Apiary.Stages.newest_entries(workspace),
          do: entry

    for {record, _event_kinds} <- rows do
      entry = Enum.find(newest, &(&1["id"] == record.key))

      %{
        id: record.id,
        kind: record.kind,
        key: record.key,
        summary: nil,
        reported_at: record.reported_at,
        opened_at: record.updated_at,
        label: nil,
        handled_on: nil,
        entry: entry,
        entry_id: entry && entry["id"],
        started_by: record.started_by
      }
    end
  end

  # The open records of the change requests that `of` keeps.
  defp rows(of) do
    Repo.all(
      from f in Fact,
        left_join: n in Node,
        on: n.id == f.adapter_id,
        where: ^of,
        where: f.state == :open and f.kind not in @left_out,
        order_by: [asc: f.reported_at, asc: f.id],
        select: {f, n.event_kinds}
    )
  end

  defp records(rows, entries) do
    for {record, event_kinds} <- rows,
        fact <-
          fact(
            %{
              id: record.id,
              kind: record.kind,
              key: record.key,
              summary: record.summary,
              reported_at: record.reported_at,
              # An open record is written when it opens, and when a session handled it, which
              # leaves the time.
              opened_at: record.updated_at,
              label: label(event_kinds, record.kind),
              handled_on: record.handled_at
            },
            %{"event" => record.kind},
            entries,
            record
          ),
        do: fact
  end

  defp feedback(true, entries) do
    fact(
      %{
        id: nil,
        kind: @feedback,
        key: nil,
        summary: nil,
        reported_at: nil,
        opened_at: nil,
        label: nil,
        handled_on: nil
      },
      %{"feedback" => "new"},
      entries,
      nil
    )
  end

  defp feedback(_none, _entries), do: []

  # One fact for each entry whose `when` names it, as one event may start several
  # processes, each handled by a session of its entry (`handled_by`); one with no entry
  # where none names it.
  defp fact(fields, condition, entries, record) do
    case Enum.filter(entries, &(&1["when"] == condition)) do
      [] ->
        [Map.merge(fields, %{entry: nil, entry_id: nil})]

      matched ->
        for entry <- matched do
          fields
          |> Map.merge(%{entry: entry, entry_id: entry["id"]})
          |> Map.update!(:handled_on, &(handled_by(record, entry["id"]) || &1))
        end
    end
  end

  # When a session of the entry `id` handled the record, where it did and another entry
  # of its kind did not yet.
  defp handled_by(%Fact{handled_by: %{} = by}, id) do
    case by do
      %{^id => at} when is_binary(at) -> elem(DateTime.from_iso8601(at), 1)
      _none -> nil
    end
  end

  defp handled_by(_record, _id), do: nil

  # Kinds are compared as strings, as the contract has it. No adapter row: no label.
  defp label(nil, _kind), do: nil

  defp label(event_kinds, kind),
    do: Enum.find_value(event_kinds, &(&1["kind"] == kind && &1["label"]))
end

defmodule Apiary.ChangeRequests do
  @moduledoc false

  # The change requests that Qory Apiary keeps, one row each
  # (`Apiary.ChangeRequests.ChangeRequest`): those that runs opened, with which row a
  # version belongs to, and those that no run opened and an adapter reported, the seen
  # rows. A seen row has no work item and no workspace. A work item is linked to a change
  # request by a row of `Apiary.ChangeRequests.Link`, which `Apiary.ChangeRequests.Matching`
  # makes from what the adapters reported, the run that opened a change request links its
  # work item with `work_item_id`, and a work item taken in from a change request has it as
  # `source_change_request_id` (`work_items_of/2`).
  #
  # A workspace has a collection (`collections_of/1`, `workspaces_of/1`) when a live
  # collection of an adapter is linked to it (`Apiary.Adapters.Collection.linked?/1`), or
  # when the workspace has a target (`targets`) with that adapter and the collection's
  # ref. `open_in_workspace_query/1` is the open rows of the collections that a workspace
  # has.
  #
  # Each version that Qory Apiary sends to an adapter (`Apiary.Artifacts.Delivery`) points
  # to its row, `artifact_versions.change_request_id`. A version follows the row of the
  # newest other version of its artifact that has one at the same adapter and collection,
  # while that row is `open` (`current/2`). When that row is `accepted` or `closed`, or
  # the artifact has none there, the send makes a row (`for_version/2`), and the
  # version's entry has no `previous`. So two versions sent to one collection before any
  # reply share one row, a version sent to another collection gets another row, and a
  # row reopened while a newer row of its collection exists gets no new version.
  #
  # Two sends of one artifact to one collection never make two rows: `for_version/2` holds the artifact's
  # work item `FOR UPDATE`, the lock that every send already holds, until the caller's
  # transaction ends.
  #
  # `external_ref` is unique per adapter and collection. A reply whose address has a ref
  # that a seen row of the organisation has folds that row into the run's row
  # (`addressed/2`). One whose ref another run's row has, a row of another organisation, or
  # a seen row that another work item was taken in from, leaves the row with no ref and no url, and logs a warning.
  #
  # A work item's page lists its rows that have a `url` (`for_details/1`): those that a run
  # of it opened, and those that it has a link to. A member links one by its address and
  # removes a link with `Apiary.ChangeRequests.Links`.
  #
  # ## Locks
  #
  # `finish/3` and `reopen/1` hold the work item of a run's row `FOR UPDATE`, and hold a
  # seen row itself `FOR UPDATE`, as it has no work item. A path that needs both takes the
  # work item first: the fold holds the run's work item, then both rows, and no path holds
  # a seen row and then waits for a work item. A fold reads which work item was taken in
  # from the seen row once it holds the row, whose lock such a take in's insert waits for;
  # it takes no lock on another work item. A link's insert takes a key share lock on
  # its work item, so a path that inserts one locks the work item before the change
  # request (`Apiary.ChangeRequests.Matching`). Links are locked after both, in the order
  # of their ids.

  import Ecto.Query, only: [from: 2, subquery: 1]

  require Logger

  alias Apiary.Access
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Collection
  alias Apiary.Artifacts.{Artifact, Handover, Version}
  alias Apiary.ChangeRequests.{ChangeRequest, Link, Matching, Slots}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.{PublicId, Repo}
  alias Apiary.Runs.Target
  alias Apiary.WorkItems
  alias Apiary.WorkItems.WorkItem

  @ref_index "change_requests_adapter_id_collection_external_ref_index"

  # What an adapter's report writes to a row, which a fold takes from the seen row.
  @reported [:external_ref, :url, :title, :change_kind, :links, :urls, :texts, :write_path] ++
              [:base_ref, :author_name, :created_at, :body, :body_format, :seen_at]

  # The evidence of a link, from the strongest.
  @evidence [:member, :recorded, :address, :key]

  @doc """
  topic/1 is the PubSub topic of the change requests of the workspace `workspace_id`:
  those of the collections that it has, and those of its work items. Its message is
  `{:change_requests_changed, [public id]}` (`broadcast/2`).
  """
  @spec topic(Ecto.UUID.t()) :: String.t()
  def topic(workspace_id) when is_binary(workspace_id), do: "change_requests:" <> workspace_id

  @doc """
  subscribe/1 subscribes the caller to the topic of the change requests of the scope's
  workspace, for a person who may read its work items (`work_item.read`, asked of the
  person as they are now): `:ok`, or `Apiary.Access`'s refusal.
  """
  @spec subscribe(Scope.t()) :: :ok | {:error, Access.reason()}
  def subscribe(%Scope{workspace: %Workspace{id: workspace_id} = workspace} = scope) do
    with :ok <- Access.authorize(scope, :"work_item.read", workspace),
         do: Phoenix.PubSub.subscribe(Apiary.PubSub, topic(workspace_id))
  end

  def subscribe(%Scope{}), do: {:error, :not_found}

  @doc """
  broadcast/2 tells that the change requests `rows` changed, as a report or a fold wrote
  them or their links to the work items `work_item_ids` changed, once the change has
  committed. Each workspace that has a
  row's collection, and that of each work item linked to the row or unlinked from it, gets
  `{:change_requests_changed, [public id]}`, and the workspace of each work item of
  `work_item_ids` gets `{:work_items_changed, [public id]}`. A message that cannot be sent
  is dropped.
  """
  @spec broadcast([ChangeRequest.t()], [Ecto.UUID.t()]) :: :ok
  def broadcast(rows, work_item_ids) do
    changed =
      Repo.all(
        from w in WorkItem,
          where: w.id in ^work_item_ids,
          select: {w.workspace_id, w.public_id}
      )

    place = &Map.take(&1, [:organisation_id, :adapter_id, :collection])
    had = rows |> Enum.uniq_by(place) |> Map.new(&{place.(&1), workspaces_of(&1)})

    for row <- rows, workspace_id <- told(row, had[place.(row)], changed) do
      Phoenix.PubSub.broadcast(
        Apiary.PubSub,
        topic(workspace_id),
        {:change_requests_changed, [row.public_id]}
      )
    end

    for {workspace_id, ids} <- Enum.group_by(changed, &elem(&1, 0), &elem(&1, 1)) do
      Phoenix.PubSub.broadcast(
        Apiary.PubSub,
        WorkItems.topic(workspace_id),
        {:work_items_changed, ids}
      )
    end

    :ok
  end

  @doc """
  broadcast/1 tells that a change request changed, or each of several, once the change has
  committed: `broadcast/2`, with the work item of the run that opened it, if any, the one
  taken in from it, if any, and each one it has a link to that no member removed.
  """
  @spec broadcast(ChangeRequest.t() | [ChangeRequest.t()]) :: :ok
  def broadcast(%ChangeRequest{} = row), do: broadcast([row])

  def broadcast(rows) when is_list(rows) do
    ids = Enum.map(rows, & &1.id)

    linked =
      from l in Link,
        where: l.change_request_id in ^ids and is_nil(l.removed_at),
        select: l.work_item_id

    taken_in = from w in WorkItem, where: w.source_change_request_id in ^ids, select: w.id
    opened = for %{work_item_id: id} when is_binary(id) <- rows, do: id
    broadcast(rows, Enum.uniq(opened ++ Repo.all(taken_in) ++ Repo.all(linked)))
  end

  # The id of the work item taken in from the change request `id`, nil for none.
  defp taken_in(id),
    do: Repo.one(from w in WorkItem, where: w.source_change_request_id == ^id, select: w.id)

  defp told(row, had, changed) do
    linked =
      Repo.all(from l in Link, where: l.change_request_id == ^row.id, select: l.workspace_id)

    Enum.uniq(
      List.wrap(row.workspace_id) ++
        had ++ linked ++ Enum.map(changed, &elem(&1, 0))
    )
  end

  @doc """
  current/2 is the row that `version` follows at `place`, the `adapter_id` and
  `collection` it is sent to: the row of the newest other version of its artifact that
  has a row at that place, while that row is `open`; nil when that row is `accepted` or
  `closed`, and when no other version of the artifact has a row there. A version sent to
  another collection, or to another adapter, follows no row of the first place. With no
  `place`, for a version whose place is not known, the rows of every place count.
  """
  @spec current(Version.t(), %{adapter_id: Ecto.UUID.t() | nil, collection: String.t()} | nil) ::
          ChangeRequest.t() | nil
  def current(version, place \\ nil)

  def current(%Version{}, %{adapter_id: nil}), do: nil

  def current(%Version{id: id, artifact_id: artifact_id}, place) do
    rows =
      from c in ChangeRequest,
        join: v in Version,
        on: v.change_request_id == c.id,
        where: v.artifact_id == ^artifact_id and v.id != ^id,
        order_by: [desc: v.number],
        limit: 1

    newest = Repo.one(at(rows, place))

    if newest && newest.state == :open, do: newest
  end

  defp at(rows, nil), do: rows

  defp at(rows, %{adapter_id: adapter_id, collection: collection}),
    do: from(c in rows, where: c.adapter_id == ^adapter_id and c.collection == ^collection)

  @doc """
  for_version/2 is the row of `version` at its send, in the caller's transaction: the row
  it follows at `place` (`current/2`), or a new one, `open`, with the origin `run`, opened now, at
  `place`: its `adapter_id`, `collection` and `path`. It holds the work item of the
  version's artifact `FOR UPDATE` first. The caller sets the version's
  `change_request_id`.
  """
  @spec for_version(Version.t(), %{
          adapter_id: Ecto.UUID.t(),
          collection: String.t(),
          path: String.t() | nil
        }) :: ChangeRequest.t()
  def for_version(%Version{} = version, %{} = place) do
    work_item =
      Repo.one!(
        from w in WorkItem,
          join: a in Artifact,
          on: a.work_item_id == w.id,
          where: a.id == ^version.artifact_id,
          lock: fragment("FOR UPDATE OF ?", w)
      )

    current(version, place) ||
      PublicId.Insert.insert!(%ChangeRequest{
        public_id: PublicId.generate(ChangeRequest.prefix()),
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        adapter_id: place.adapter_id,
        collection: place.collection,
        path: place.path,
        opened_at: DateTime.utc_now()
      })
  end

  @typedoc "A change request as a work item's page lists it."
  @type line :: %{
          id: String.t(),
          ref: String.t() | nil,
          url: String.t(),
          linked_by: :run | :evidence | :member,
          state: :open | :handed_over | :conflicts | :accepted | :closed,
          checks: :failing | :running | nil,
          behind: boolean
        }

  @doc """
  for_details/1 is the change requests of `work_item` that have a `url`, as its page lists
  them, those that a run of it opened and those it has a link to that no member removed
  (`Apiary.ChangeRequests.Link`): one group for each adapter and collection, the group with
  the newest `opened_at` first, and in a group the newest first. A row with no `url` is in
  no group, so a work item with none has no group; nor is the change request that the work
  item was taken in from.

  A group's `heading` is the `path` of its rows; where they have none, the `title` of
  the adapter's collection with that ref in the work item's organisation, a live one,
  else the one that ended last; nil where neither exists.

  A line has the row's `public_id` as `id`, its `external_ref` as `ref`, its `url`, what
  links it (`linked_by`: the run that opened it, the evidence, or a member), and its slots
  (`Apiary.ChangeRequests.Slots`). For a run's row, handed over is the value last written to
  the change request: `delivery_handed_over` of the row's newest version that has a
  `delivery_seq`, false for a row with none. For a seen row it is `handed_over_reported`.
  """
  @spec for_details(WorkItem.t()) :: [%{heading: String.t() | nil, lines: [line, ...]}]
  def for_details(%WorkItem{id: id, organisation_id: organisation_id} = work_item) do
    # Read first, so the read of the change requests uses its indexes.
    links =
      from(l in Link,
        where: l.work_item_id == ^id and is_nil(l.removed_at),
        select: {l.change_request_id, l.evidence}
      )
      |> Repo.all()
      |> Map.new()

    linked_ids = Map.keys(links)

    rows =
      Repo.all(
        from c in ChangeRequest,
          where: c.work_item_id == ^id or c.id in ^linked_ids,
          where: not is_nil(c.url),
          order_by: [desc: c.opened_at, desc: c.id]
      )
      |> Enum.reject(&(&1.id == work_item.source_change_request_id))

    ids = Enum.map(rows, & &1.id)
    kinds = open_kinds(ids)
    handed_over = last_written(ids)

    by_place(organisation_id, rows, fn row ->
      row
      |> Slots.of(Map.get(kinds, row.id, []), handed_over?(row, handed_over))
      |> Map.merge(%{
        id: row.public_id,
        ref: row.external_ref,
        url: row.url,
        linked_by: linked_by(row, links[row.id], id)
      })
    end)
  end

  @doc false
  # by_place/3 is `rows`, change requests of the organisation, in the groups of
  # `for_details/1`, in the order of `rows`, each row as the line that `line` gives.
  @spec by_place(Ecto.UUID.t(), [ChangeRequest.t()], (ChangeRequest.t() -> line)) ::
          [%{heading: String.t() | nil, lines: [line, ...]}]
        when line: map
  def by_place(organisation_id, rows, line) do
    titles = titles(organisation_id, rows)
    place = &{&1.adapter_id, &1.collection}
    places = Enum.group_by(rows, place)

    for key <- rows |> Enum.map(place) |> Enum.uniq() do
      of_place = Map.fetch!(places, key)

      %{
        heading: Enum.find_value(of_place, & &1.path) || titles[key],
        lines: Enum.map(of_place, line)
      }
    end
  end

  defp handed_over?(%ChangeRequest{origin: :seen} = row, _written), do: row.handed_over_reported
  defp handed_over?(%ChangeRequest{id: id}, written), do: Map.get(written, id, false)

  defp linked_by(%ChangeRequest{work_item_id: id}, _evidence, id), do: :run
  defp linked_by(_row, :member, _id), do: :member
  defp linked_by(_row, _evidence, _id), do: :evidence

  # The kinds of the open records of each row.
  defp open_kinds([]), do: %{}

  defp open_kinds(ids) do
    from(f in Fact,
      where: f.change_request_id in ^ids and f.state == :open,
      select: {f.change_request_id, f.kind}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # `delivery_handed_over` of each row's newest version that has an entry.
  defp last_written([]), do: %{}

  defp last_written(ids) do
    from(v in Version,
      where: v.change_request_id in ^ids and not is_nil(v.delivery_seq),
      distinct: v.change_request_id,
      order_by: [v.change_request_id, desc: v.number, desc: v.id],
      select: {v.change_request_id, v.delivery_handed_over}
    )
    |> Repo.all()
    |> Map.new()
  end

  # The title of the organisation's collection of each adapter and ref among the rows
  # that have no path: a live collection's, else that of the one that ended last. The
  # rows come best first, and the last of a key stays in a map, so they are reversed.
  defp titles(organisation_id, rows) do
    case for %{path: nil, adapter_id: adapter_id} = row when is_binary(adapter_id) <- rows,
             uniq: true,
             do: {adapter_id, row.collection} do
      [] ->
        %{}

      places ->
        from(c in Collection,
          where: c.organisation_id == ^organisation_id,
          where: c.adapter_id in ^Enum.map(places, &elem(&1, 0)),
          where: c.external_ref in ^Enum.map(places, &elem(&1, 1)),
          where: not is_nil(c.title),
          order_by: [desc_nulls_first: c.ended_at, desc: c.inserted_at],
          select: {{c.adapter_id, c.external_ref}, c.title}
        )
        |> Repo.all()
        |> Enum.reverse()
        |> Map.new()
    end
  end

  @doc """
  addressed/2 sets the `url` and `external_ref` of the row `id` to the `url` and `ref` of
  `address`, the address of an adapter's reply, each where the address has the member: an
  address with a url and no ref keeps the row's `external_ref`. It changes nothing for no
  row, for no address, and for an address with neither member.

  When a seen row of the same organisation, adapter and collection has the ref, that row
  is folded into this one, in one transaction that holds the row's work item, then both
  rows, `FOR UPDATE`. The row takes the ref and the url, the address's where it has one,
  and what the adapter reported on the seen row, its `write_path` and `body` included. The
  more final `state` of the two rows stays, with its `ended_at`: accepted, then closed, then
  open. The seen row's records move to it, with its work item and workspace,
  except one whose kind and key the row has a record of. So do the seen row's links,
  except one to the row's work item. Where both rows have a link to one work item, the
  row's stays, with the strongest evidence of the two and a removal mark that either has.
  Where the row's work item was taken in from the seen row, its source is then the row.
  A run of the queue that names the seen row names the row.
  The seen row is deleted. The answer is then `{:folded, id}`, and the caller calls
  `folded/1` once its transaction has committed.

  When another run's row of the same adapter and collection has the ref, a row of
  another organisation, or a seen row that another work item was taken in from, the row keeps no address: its `url` and `external_ref` become nil,
  also when it had them, and a warning with both public ids is logged.

  The write runs in a savepoint, so the caller's transaction goes on. `:ok` in every case
  but a fold.
  """
  @spec addressed(Ecto.UUID.t() | nil, map | nil) :: :ok | {:folded, Ecto.UUID.t()}
  def addressed(id, %{} = address) when is_binary(id) do
    set =
      for {member, field} <- [{"url", :url}, {"ref", :external_ref}],
          Map.has_key?(address, member),
          do: {field, address[member]}

    if set == [], do: :ok, else: set_address(id, set)
  end

  def addressed(_id, _address), do: :ok

  # In a transaction, a refused statement aborts it, so the write runs in a savepoint,
  # which the refusal rolls back.
  defp set_address(id, set) do
    opts = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

    Repo.update_all(
      from(c in ChangeRequest, where: c.id == ^id),
      [set: set],
      opts
    )

    :ok
  rescue
    error in Postgrex.Error ->
      if error.postgres[:constraint] == @ref_index,
        do: taken(id, set),
        else: reraise(error, __STACKTRACE__)
  end

  defp taken(id, set) do
    row = Repo.get!(ChangeRequest, id)

    case holder(row, set[:external_ref]) do
      %ChangeRequest{origin: :seen, organisation_id: organisation_id} = seen
      when organisation_id == row.organisation_id ->
        fold(row, seen, set)

      holder ->
        keep_no_address(row, holder)
    end
  end

  defp holder(row, ref) do
    Repo.one(
      from c in ChangeRequest,
        where: c.adapter_id == ^row.adapter_id and c.collection == ^row.collection,
        where: c.external_ref == ^ref and c.id != ^row.id
    )
  end

  defp keep_no_address(%ChangeRequest{id: id} = row, holder) do
    {1, _rows} =
      Repo.update_all(from(c in ChangeRequest, where: c.id == ^id),
        set: [url: nil, external_ref: nil]
      )

    Logger.warning(
      "change request keeps no address, another change request has its ref " <>
        "change_request=#{row.public_id} holder=#{holder && holder.public_id}"
    )
  end

  # The seen row may be gone by the time it is held, folded or deleted: the address is then
  # set as if it had not been there.
  defp fold(%ChangeRequest{id: id} = run, %ChangeRequest{id: seen_id}, set) do
    {:ok, result} =
      Repo.transact(fn ->
        {:ok, _work_item_id} = hold(run)

        rows =
          Repo.all(
            from c in ChangeRequest,
              where: c.id in ^[id, seen_id],
              order_by: c.id,
              lock: "FOR UPDATE",
              select_merge: %{body: c.body}
          )

        # Read under the work item's lock, the workspace is where the work item is now.
        run = Enum.find(rows, &(&1.id == id))

        case Enum.find(rows, &(&1.id == seen_id)) do
          nil -> {:ok, set_address(id, set)}
          seen -> {:ok, fold_held(run, seen, set)}
        end
      end)

    result
  end

  # A seen row that another work item was taken in from stays as it is: the run's row has
  # no place for that work item.
  defp fold_held(run, seen, set) do
    case taken_in(seen.id) do
      nil -> fold_into(run, seen, set)
      id when id == run.work_item_id -> fold_source(run, seen, set)
      _another -> keep_no_address(run, seen)
    end
  end

  # The work item that was taken in from the seen row, which the fold holds, has the run's
  # row as its source, before the seen row goes.
  defp fold_source(run, seen, set) do
    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^run.work_item_id),
        set: [source_change_request_id: run.id]
      )

    fold_into(run, seen, set)
  end

  # A Start a run on a comment of the seen row that still waits is dropped with its mark
  # (`Apiary.Facts.Comments.unmark_waiting/1`): no run names the seen row once it goes.
  defp fold_into(run, seen, set) do
    :ok = Facts.Comments.unmark_waiting(seen.id)
    move_records(run, seen)
    move_links(run, seen)
    move_names(run, seen)
    Repo.delete_all(from c in ChangeRequest, where: c.id == ^seen.id)

    final = Enum.max_by([run, seen], &finality/1)

    taken =
      seen
      |> Map.take(@reported)
      |> Map.merge(Map.take(final, [:state, :ended_at]))
      |> Map.merge(Map.new(set))

    {:ok, _row} = set(run.id, Map.to_list(taken))
    :ok = Facts.reported_handed_over(run.id)
    {:folded, run.id}
  end

  defp finality(%ChangeRequest{state: :open}), do: 0
  defp finality(%ChangeRequest{state: :closed}), do: 1
  defp finality(%ChangeRequest{state: :accepted}), do: 2

  # The records of the seen row go to the run's row, but those of a kind and key that it
  # has, which go with the seen row.
  defp move_records(run, seen) do
    Repo.update_all(
      from(f in Fact,
        as: :record,
        where: f.change_request_id == ^seen.id,
        where:
          not exists(
            from o in Fact,
              where: o.change_request_id == ^run.id,
              where: o.kind == parent_as(:record).kind and o.key == parent_as(:record).key,
              select: 1
          )
      ),
      set: [
        change_request_id: run.id,
        work_item_id: run.work_item_id,
        workspace_id: run.workspace_id
      ]
    )
  end

  # A run of the queue that names the seen row names the run's row, so a claim refuses it
  # (`Apiary.Dispatches.WritableChanges`): with the seen row gone it would name none, and
  # start on the work item's branch in place of the change request a member chose.
  defp move_names(run, seen) do
    Repo.update_all(
      from(r in DispatchRun, where: r.named_change_request_id == ^seen.id),
      set: [named_change_request_id: run.id]
    )
  end

  # The links of the seen row go to the run's row, but one to the run's work item, which
  # goes with the seen row. The links of both are locked in the order of their ids, as an
  # undo locks those of its work item.
  defp move_links(run, seen) do
    {kept, moved} =
      Repo.all(
        from l in Link,
          where: l.change_request_id in ^[run.id, seen.id],
          order_by: l.id,
          lock: "FOR UPDATE"
      )
      |> Enum.reject(&(&1.work_item_id == run.work_item_id))
      |> Enum.split_with(&(&1.change_request_id == run.id))

    kept = Map.new(kept, &{&1.work_item_id, &1})

    for link <- moved do
      case kept[link.work_item_id] do
        nil -> update_link(link.id, change_request_id: run.id)
        kept -> merge(kept, link)
      end
    end
  end

  # The link of the run's row to a work item that the seen row is linked to as well.
  defp merge(kept, link) do
    strongest = Enum.min_by([kept, link], &strength/1)
    removed = Enum.find([kept, link], kept, & &1.removed_at)

    update_link(kept.id,
      evidence: strongest.evidence,
      added_by_id: strongest.added_by_id,
      removed_at: removed.removed_at,
      removed_by_id: removed.removed_by_id
    )
  end

  defp strength(%Link{evidence: evidence}), do: Enum.find_index(@evidence, &(&1 == evidence))

  defp update_link(id, set) do
    {1, _rows} =
      Repo.update_all(from(l in Link, where: l.id == ^id),
        set: [{:updated_at, DateTime.utc_now()} | set]
      )
  end

  @doc """
  folded/1 is what follows a fold into the change request `id` (`addressed/2`), once its
  transaction has committed: its links are recomputed
  (`Apiary.ChangeRequests.Matching.relink/2`), and the workspaces of its work items are
  told, once (`broadcast/2`).
  """
  @spec folded(Ecto.UUID.t()) :: :ok
  def folded(id) when is_binary(id) do
    case Matching.relink(id, DateTime.utc_now()) do
      nil ->
        :ok

      {row, changed} ->
        linked =
          Repo.all(from l in Link, where: l.change_request_id == ^id, select: l.work_item_id)

        broadcast([row], Enum.uniq([row.work_item_id | linked ++ changed]))
    end
  end

  @doc """
  finish/3 ends the change request `change_request`: its `state` becomes `state`,
  `:accepted` or `:closed`, and its `ended_at` becomes `at`. It holds the work item
  `FOR UPDATE` in a transaction, so it never crosses a write of an entry
  (`Apiary.Artifacts.Handover.sync/2`), which writes nothing for an ended row. For a seen
  row, which has no work item, it holds the row `FOR UPDATE`.
  `{:ok, change_request}` as written, or `{:error, :not_found}` once the row is gone.
  """
  @spec finish(ChangeRequest.t(), :accepted | :closed, DateTime.t()) ::
          {:ok, ChangeRequest.t()} | {:error, :not_found}
  def finish(%ChangeRequest{id: id} = change_request, state, %DateTime{} = at)
      when state in [:accepted, :closed] do
    Repo.transact(fn ->
      with {:ok, _work_item_id} <- hold(change_request),
           do: set(id, state: state, ended_at: at)
    end)
  end

  @doc """
  reopen/1 opens the ended change request `change_request` again: its `state` becomes
  `:open` and its `ended_at` nil. Then, under the work item's lock, it writes again the
  entry of the row's newest version where the work item's `handed_over` or the outcome of
  its verification differs from the value last written
  (`Apiary.Artifacts.Handover.sync/2`). A seen row has no version and no work item: it is
  held `FOR UPDATE`, and no entry is written.
  `{:ok, change_request}` as written, or `{:error, :not_found}` once the row is gone.
  """
  @spec reopen(ChangeRequest.t()) :: {:ok, ChangeRequest.t()} | {:error, :not_found}
  def reopen(%ChangeRequest{id: id} = change_request) do
    Repo.transact(fn ->
      with {:ok, work_item_id} <- hold(change_request),
           {:ok, row} <- set(id, state: :open, ended_at: nil) do
        if work_item_id, do: :ok = Handover.sync(work_item_id)
        {:ok, row}
      end
    end)
  end

  # The id of the row's work item, held `FOR UPDATE`; for a seen row, which has none,
  # nil, with the row held `FOR UPDATE`.
  defp hold(%ChangeRequest{origin: :seen, id: id}) do
    held =
      Repo.one(
        from c in ChangeRequest,
          where: c.id == ^id and c.origin == :seen,
          lock: "FOR UPDATE",
          select: c.id
      )

    if held, do: {:ok, nil}, else: {:error, :not_found}
  end

  defp hold(%ChangeRequest{id: id}) do
    held =
      Repo.one(
        from w in WorkItem,
          join: c in ChangeRequest,
          on: c.work_item_id == w.id,
          where: c.id == ^id,
          lock: fragment("FOR UPDATE OF ?", w),
          select: w.id
      )

    if held, do: {:ok, held}, else: {:error, :not_found}
  end

  defp set(id, set) do
    case Repo.update_all(from(c in ChangeRequest, where: c.id == ^id, select: c), set: set) do
      {1, [row]} -> {:ok, row}
      {0, []} -> {:error, :not_found}
    end
  end

  @typedoc "An adapter's collection, as a change request has it."
  @type place :: %{
          required(:organisation_id) => Ecto.UUID.t(),
          required(:adapter_id) => Ecto.UUID.t() | nil,
          required(:collection) => String.t() | nil,
          optional(any) => any
        }

  @doc """
  collections_of/1 is the collections that the workspace `workspace_id` has: each live
  collection of its organisation that is linked to it
  (`Apiary.Adapters.Collection.linked?/1`), and each one that a target of the workspace
  has the adapter and the ref of, such as a collection of a source without items.
  """
  @spec collections_of(Ecto.UUID.t()) :: [Collection.t()]
  def collections_of(workspace_id) when is_binary(workspace_id) do
    ids = from h in subquery(had()), where: h.workspace_id == ^workspace_id, select: h.id
    Repo.all(from c in Collection, where: c.id in subquery(ids), order_by: c.id)
  end

  @doc """
  workspaces_of/1 is the ids of the workspaces that have the collection of `place`, a
  change request or a map with its `organisation_id`, `adapter_id` and `collection`, the
  collection's ref (`collections_of/1`). It is empty for a place with no live collection,
  and for one whose adapter's row is gone.
  """
  @spec workspaces_of(place) :: [Ecto.UUID.t()]
  def workspaces_of(%{adapter_id: nil}), do: []
  def workspaces_of(%{collection: nil}), do: []

  def workspaces_of(%{organisation_id: organisation_id, adapter_id: adapter_id, collection: ref}) do
    Repo.all(
      from h in subquery(had()),
        where: h.organisation_id == ^organisation_id and h.adapter_id == ^adapter_id,
        where: h.external_ref == ^ref,
        distinct: true,
        select: h.workspace_id
    )
  end

  @doc """
  open_in_workspace_query/1 is a query of the open change requests, those that runs opened
  and the seen ones, of the collections that the workspace `workspace_id` has
  (`collections_of/1`): one row for each change request, in no order.
  """
  @spec open_in_workspace_query(Ecto.UUID.t()) :: Ecto.Query.t()
  def open_in_workspace_query(workspace_id) when is_binary(workspace_id),
    do: from(c in in_workspace_query(workspace_id), where: c.state == :open)

  @doc """
  in_workspace_query/1 is `open_in_workspace_query/1` with the accepted and the closed
  change requests too.
  """
  @spec in_workspace_query(Ecto.UUID.t()) :: Ecto.Query.t()
  def in_workspace_query(workspace_id) when is_binary(workspace_id) do
    from c in ChangeRequest,
      as: :change_request,
      where:
        exists(
          from h in subquery(had()),
            where: h.workspace_id == ^workspace_id,
            where: h.organisation_id == parent_as(:change_request).organisation_id,
            where: h.adapter_id == parent_as(:change_request).adapter_id,
            where: h.external_ref == parent_as(:change_request).collection,
            select: 1
        )
  end

  # One row for each live collection and each workspace that has it: the collection's
  # `id`, `organisation_id`, `adapter_id` and `external_ref`, and the `workspace_id`.
  defp had do
    linked =
      from c in Collection,
        join: n in Node,
        on: n.id == c.adapter_id,
        where: is_nil(c.ended_at) and not is_nil(c.workspace_id),
        where: c.backlog and c.items and n.items,
        select: %{
          id: c.id,
          organisation_id: c.organisation_id,
          adapter_id: c.adapter_id,
          external_ref: c.external_ref,
          workspace_id: c.workspace_id
        }

    targeted =
      from c in Collection,
        join: t in Target,
        on:
          t.organisation_id == c.organisation_id and t.adapter_id == c.adapter_id and
            t.collection_external_ref == c.external_ref,
        where: is_nil(c.ended_at),
        select: %{
          id: c.id,
          organisation_id: c.organisation_id,
          adapter_id: c.adapter_id,
          external_ref: c.external_ref,
          workspace_id: t.workspace_id
        }

    from l in linked, union: ^targeted
  end

  @doc """
  noun/1 is what its integration calls the change request `id`
  (`Apiary.Adapters.change_noun/2`), `%{one:, other:}`; nil, for the default, where the
  integration names none or is gone, and for no change request.
  """
  @spec noun(Ecto.UUID.t() | nil) :: %{one: String.t(), other: String.t()} | nil
  def noun(nil), do: nil

  def noun(id) do
    query =
      from c in ChangeRequest,
        join: n in Node,
        on: n.id == c.adapter_id,
        where: c.id == ^id,
        select: {n, c.change_kind}

    with {adapter, kind} <- Repo.one(query),
         do: Apiary.Adapters.change_noun(adapter, List.wrap(kind))
  end

  @doc """
  work_items_of/2 is the work items of the workspace `workspace_id` that each change
  request of `ids` has, in one query: a map from each id that has any to its work items,
  the oldest first. A change request has the work item of the run that opened it, the one
  that was taken in from it, and each work item linked to it by a link that no member removed
  (`Apiary.ChangeRequests.Link`). A work item of another workspace is in no list, nor is
  one whose take in was undone.
  """
  @spec work_items_of([Ecto.UUID.t()], Ecto.UUID.t()) :: %{Ecto.UUID.t() => [WorkItem.t(), ...]}
  def work_items_of(ids, workspace_id) when is_list(ids) and is_binary(workspace_id) do
    opened =
      from c in ChangeRequest,
        where: c.id in ^ids and c.workspace_id == ^workspace_id,
        select: %{change_request_id: c.id, work_item_id: c.work_item_id}

    linked =
      from l in Link,
        where: l.change_request_id in ^ids and l.workspace_id == ^workspace_id,
        where: is_nil(l.removed_at),
        select: %{change_request_id: l.change_request_id, work_item_id: l.work_item_id}

    taken_in =
      from w in WorkItem,
        where: w.source_change_request_id in ^ids and w.workspace_id == ^workspace_id,
        select: %{change_request_id: w.source_change_request_id, work_item_id: w.id}

    from(p in subquery(from o in opened, union: ^linked, union: ^taken_in),
      join: w in WorkItem,
      on: w.id == p.work_item_id,
      where: w.state != :undone,
      order_by: [w.inserted_at, w.id],
      select: {p.change_request_id, w}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc """
  slots/1 is the slots (`Apiary.ChangeRequests.Slots`) of each of `rows`, by the row's id.
  For a run's row, handed over is the value last written to the change request, as in
  `for_details/1`; for a seen row it is `handed_over_reported`.
  """
  @spec slots([ChangeRequest.t()]) :: %{Ecto.UUID.t() => Slots.t()}
  def slots(rows) when is_list(rows) do
    ids = Enum.map(rows, & &1.id)
    kinds = open_kinds(ids)
    handed_over = last_written(ids)

    Map.new(rows, fn row ->
      {row.id, Slots.of(row, Map.get(kinds, row.id, []), handed_over?(row, handed_over))}
    end)
  end
end

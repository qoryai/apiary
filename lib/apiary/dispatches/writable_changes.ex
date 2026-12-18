defmodule Apiary.Dispatches.WritableChanges do
  # The change requests that a claimed run may write to, besides what it delivers: the
  # `change_requests` of its documents (`Apiary.Dispatches.Handover`), and where its push
  # credentials reach (`Apiary.Runs.RunCredentials.change_request_entries/6`).
  #
  # `sources/1` is the change requests of a run, each with why the run may write to it:
  # the one its work item was taken in from (`Apiary.WorkItems.WorkItem`,
  # `source_change_request_id`), `:source`, and the one that a member named for it
  # (`Apiary.Dispatches.DispatchRun`, `named_change_request_id`), `:named`; one that is
  # both is listed once, as `:source`. Nothing that an adapter reported and nothing that a
  # person outside the organisation wrote is a source: a key, an address or a link alone
  # never lets a run push.
  #
  # `grouped/1` is the change request of each live work item that the run's work item
  # groups (`Apiary.WorkItems.Group`), `:grouped`, which a run that pushes lists after its
  # sources: it writes the place of each. It is the change request that the grouped work
  # item was taken in from while it is open, checked as a source is; else, in each target
  # of that work item (`Apiary.WorkItems.WorkItemTarget.targets/1`), the open one that a
  # run of it opened in that target's collection, else none: then the item has no `ref`,
  # and its `write_path` is that work item's place in the target
  # (`Apiary.Dispatches.WritePlace.work_place/2`), as for a source that was accepted or
  # closed. For a change request that a run opened, its `write_path` is the one the
  # adapter reported, else that place. Such a place starts as every run's place does, and
  # is the one place outside its own that a run pushes to. Each is read with the adapter
  # of the grouped work item's change request or target, which can differ from the run's,
  # and the run's documents list that adapter's public id (`adapter`).
  #
  # A run at any access level lists the source: it checks it out, and writes to it only
  # where it pushes, at level `write` and not as a start run
  # (`Apiary.Runs.RunCredentials.change_request_entries/6`). The source is left out, and
  # the run goes on, where a run opened it: the run's own branch is that change
  # request's. A named change request is never left out, the source a member also named
  # included.
  #
  # A run that pushes nothing lists the source as it stands, closed, accepted or with a
  # `write_path` it could not push to included, and leaves it out, and goes on, where it
  # fails one of the other conditions below, such as a collection that is no longer the
  # workspace's.
  #
  # `form/4` reads each of them at the run's claim, without a lock, and a run that pushes,
  # or names the change request, ends `change_request_unwritable` before its first
  # session unless all of these hold:
  #
  #   * for a named change request, the run's access level is `write`
  #     (`Apiary.Runs.RunCredentials.run_access/2`). It is no higher than its workflow's,
  #     so a workflow that reads is never given a push;
  #   * for a named change request, no other work item was taken in from it: that work
  #     item's runs write to it;
  #   * its target is one that a collection's integration can change
  #     (`Apiary.Runs.RunCredentials.work_collection/3`);
  #   * the change request is one that an adapter reported and no run opened, is open, and
  #     has a `write_path`, which is not its `base_ref`: a run never pushes to the branch
  #     a change request merges into; and which does not start as every run's place does
  #     (`Apiary.Lingo.Domain.write_place_prefix/1`, `qory/` in software): a run pushes to
  #     another work item's place only as its group's run (`grouped/1`); and
  #     which is not its collection's `default_ref`, where the adapter reported one
  #     (`writes_default_ref?/1`). Where it reported none, the system's own protection of
  #     that ref is the guard;
  #   * it is of the run's organisation, and of the adapter of that collection;
  #   * its collection is one that the run's workspace has
  #     (`Apiary.ChangeRequests.in_workspace_query/1`), is assigned to that workspace, is
  #     live on a connected connection, and is its target itself: qory finds a change
  #     request's place by the ref of the place's target;
  #   * the collection and the run's target are one place by both their ref and their
  #     address, or two places by both.
  #
  # The last keeps a run off the target's checkout for a change request of another place,
  # as qory tells places apart by the ref alone.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, only: [from: 2, dynamic: 1, dynamic: 2]

  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.ChangeRequests
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.WorkItems.WorkItem

  @typedoc """
  A change request that a run may write to: why, its collection's ref, its ref (nil for a
  grouped work item's place with no change request), where the run writes, the ref it
  merges into (nil for none), and its place: `:target`, the run's target, or the
  collection of another place, with its connection and its adapter. A grouped work
  item's also has the public id of the adapter it was read with, `adapter`.
  """
  @type change :: %{
          optional(:adapter) => String.t(),
          why: :source | :named | :grouped,
          collection: String.t(),
          ref: String.t() | nil,
          write_path: String.t(),
          base_ref: String.t() | nil,
          place: :target | {Collection.t(), Connection.t(), Node.t()}
        }

  @doc false
  # form/4 is the change requests that the run of the queue `dispatch_run` may write to,
  # whose target is `target` (nil for none), whose work entry comes from `collection`
  # (`Apiary.Runs.RunCredentials.work_collection/3`, nil for none) and whose access level
  # is `level`: `{:ok, []}` for none, or `{:end, :change_request_unwritable}` (the
  # moduledoc).
  @spec form(
          DispatchRun.t(),
          Apiary.Lingo.Domain.target() | nil,
          {Collection.t(), Connection.t(), Node.t()} | nil,
          atom
        ) :: {:ok, [change]} | {:end, :change_request_unwritable}
  def form(%DispatchRun{} = dispatch_run, target, collection, level) do
    sources = sources(dispatch_run)
    prefix = if sources != [], do: place_prefix(dispatch_run.workspace_id)
    level = {level, prefix}

    sources
    |> Enum.reduce_while({:ok, []}, fn {why, id}, {:ok, changes} ->
      case why_change(dispatch_run, why, id, target, collection, level) do
        :left_out -> {:cont, {:ok, changes}}
        nil -> {:halt, {:end, :change_request_unwritable}}
        change -> {:cont, {:ok, changes ++ [Map.put(change, :why, why)]}}
      end
    end)
    |> with_grouped(dispatch_run, target, collection, level)
  end

  # The changes of a run that pushes, with the grouped work items' after them (the
  # moduledoc).
  defp with_grouped({:ok, changes}, dispatch_run, target, collection, {level, _prefix}) do
    if pushes?(dispatch_run, level) do
      prefix = place_prefix(dispatch_run.workspace_id)

      dispatch_run.work_item_id
      |> grouped()
      |> Enum.reduce_while({:ok, changes}, fn entry, {:ok, changes} ->
        case grouped_change(dispatch_run, entry, target, collection, prefix) do
          nil -> {:halt, {:end, :change_request_unwritable}}
          change -> {:cont, {:ok, changes ++ [Map.put(change, :why, :grouped)]}}
        end
      end)
    else
      {:ok, changes}
    end
  end

  defp with_grouped(ended, _dispatch_run, _target, _collection, _level), do: ended

  # A grouped work item's change request is checked as a source is; its place, as a
  # change request of the run's target or of another of the workspace's collections. Both
  # with the entry's adapter, whose public id the change keeps; none for a change request
  # whose adapter is gone.
  defp grouped_change(dispatch_run, entry, %{} = target, {_collection, _connection, _a}, prefix) do
    with id when is_binary(id) <- entry.adapter_id,
         %Node{} = adapter <- Repo.get(Node, id),
         %{} = change <- adapter_change(dispatch_run, entry, target, adapter, prefix) do
      Map.put(change, :adapter, adapter.public_id)
    else
      _none -> nil
    end
  end

  defp grouped_change(_dispatch_run, _entry, _target, _collection, _prefix), do: nil

  defp adapter_change(dispatch_run, %{id: id}, target, adapter, prefix) when is_binary(id),
    do: change(dispatch_run, id, target, {nil, nil, adapter}, prefix)

  defp adapter_change(dispatch_run, entry, target, adapter, _prefix) do
    query =
      from [s, n] in workspace_collection(dispatch_run.workspace_id),
        where: s.organisation_id == ^dispatch_run.organisation_id,
        where: s.adapter_id == ^adapter.id and s.external_ref == ^entry.collection,
        select: {s, n}

    with {collection, connection} <- Repo.one(query),
         place when place != nil <- place(target, {collection, connection, adapter}) do
      entry |> Map.drop([:id, :adapter_id]) |> Map.put(:place, place)
    end
  end

  @doc false
  # grouped/1 is the change request of each work item that the work item `work_item_id`
  # groups, as the moduledoc says, read without a lock: `%{id:, collection:, ref:,
  # write_path:, base_ref:, adapter_id:}`, `id` the id of the change request that the
  # grouped work item was taken in from, nil for any other, and `adapter_id` the adapter of
  # the change request, else of the target of the place. A grouped work item with no place
  # and no such change request has none; a run with no work item groups none.
  @spec grouped(Ecto.UUID.t() | nil) :: [map]
  def grouped(nil), do: []

  def grouped(work_item_id) do
    for member <- Apiary.WorkItems.Group.grouped(work_item_id),
        entry <- grouped_entries(member),
        do: entry
  end

  defp grouped_entries(%WorkItem{source_change_request_id: id} = member) when is_binary(id) do
    case Repo.get(ChangeRequests.ChangeRequest, id) do
      %{origin: :seen, state: :open, write_path: path} = row when is_binary(path) ->
        [%{entry(row) | id: id}]

      _ended ->
        grouped_places(member)
    end
  end

  defp grouped_entries(member), do: grouped_places(member)

  # The place of `member` in each of its targets, else the open change request that a run
  # of it opened there.
  defp grouped_places(%WorkItem{} = member) do
    for target <- Apiary.WorkItems.WorkItemTarget.targets(member),
        place = Apiary.Dispatches.WritePlace.work_place(member, target) do
      opened =
        Repo.one(
          from c in ChangeRequests.ChangeRequest,
            where: c.work_item_id == ^member.id and c.origin == :run and c.state == :open,
            where: c.adapter_id == ^target.adapter_id and c.collection == ^place.collection,
            order_by: [desc: c.opened_at, desc: c.id],
            limit: 1
        )

      if opened,
        do: %{entry(opened) | write_path: opened.write_path || place.path},
        else: %{
          id: nil,
          collection: place.collection,
          ref: nil,
          write_path: place.path,
          base_ref: nil,
          adapter_id: target.adapter_id
        }
    end
  end

  defp entry(row),
    do: %{
      id: nil,
      collection: row.collection,
      ref: row.external_ref,
      write_path: row.write_path,
      base_ref: row.base_ref,
      adapter_id: row.adapter_id
    }

  @doc false
  # folders/1 is the folder of each change request that the run of the queue
  # `dispatch_run` lists in its documents, as its claim stored them (`runs.run_documents`):
  # its name as qory gives it (`Apiary.Runs.RunCredentials.folder_name/1`), its
  # collection, and the id of the workspace's target of its adapter and collection, nil
  # for none; a grouped work item's place has the adapter that the documents list. A source
  # that the documents leave out has none. Read without a lock; a change request gone
  # since the claim has none. qory gives two change requests with one collection and
  # `write_path` one folder, and a run lists one.
  @spec folders(DispatchRun.t()) :: [
          %{name: String.t(), collection: String.t(), target_id: Ecto.UUID.t() | nil}
        ]
  def folders(%DispatchRun{} = dispatch_run) do
    sources = sources(dispatch_run)

    if sources == [] and not groups?(dispatch_run.work_item_id) do
      []
    else
      listed = listed(dispatch_run)
      listed_folders(dispatch_run, sources, listed) ++ grouped_folders(dispatch_run, listed)
    end
  end

  defp groups?(nil), do: false

  defp groups?(work_item_id),
    do: Repo.exists?(from l in Apiary.WorkItems.Group, where: l.group_id == ^work_item_id)

  # The folder of each grouped work item's place that the documents list, with the target
  # of the workspace of its collection and the adapter that they list for it, else, in
  # documents stored before they listed one, the run's work item's adapter.
  defp grouped_folders(%DispatchRun{} = run, listed) do
    for {"grouped", collection, ref, path, adapter} <- listed do
      %{
        name:
          Apiary.Runs.RunCredentials.folder_name(%{
            collection: collection,
            ref: ref,
            write_path: path
          }),
        collection: collection,
        target_id:
          Repo.one(
            from t in Apiary.Runs.Target,
              join: n in Node,
              on: n.id == t.adapter_id,
              where: t.workspace_id == ^run.workspace_id,
              where: ^of_adapter(run, adapter),
              where: t.collection_external_ref == ^collection,
              select: t.id
          )
      }
    end
  end

  defp of_adapter(_run, adapter) when is_binary(adapter),
    do: dynamic([_t, n], n.public_id == ^adapter)

  defp of_adapter(%DispatchRun{work_item_id: id}, nil) do
    adapter_id = id && Repo.one(from w in WorkItem, where: w.id == ^id, select: w.adapter_id)
    if adapter_id, do: dynamic([t], t.adapter_id == ^adapter_id), else: dynamic(false)
  end

  defp listed_folders(_dispatch_run, [], _listed), do: []
  defp listed_folders(_dispatch_run, _sources, []), do: []

  defp listed_folders(%DispatchRun{organisation_id: organisation_id} = run, sources, listed) do
    listed = for {why, collection, ref, _path, _adapter} <- listed, do: {why, collection, ref}
    whys = Map.new(sources, fn {why, id} -> {id, Atom.to_string(why)} end)
    ids = Map.keys(whys)

    Repo.all(
      from c in ChangeRequests.ChangeRequest,
        where: c.id in ^ids and c.organisation_id == ^organisation_id,
        left_join: t in Apiary.Runs.Target,
        on:
          t.workspace_id == ^run.workspace_id and t.adapter_id == c.adapter_id and
            t.collection_external_ref == c.collection,
        select: %{id: c.id, collection: c.collection, ref: c.external_ref, target_id: t.id}
    )
    |> Enum.filter(&({whys[&1.id], &1.collection, &1.ref} in listed))
    |> Enum.map(fn change ->
      change
      |> Map.put(:name, Apiary.Runs.RunCredentials.folder_name(change))
      |> Map.drop([:id, :ref])
    end)
  end

  # The `{why, collection, ref, write_path, adapter}` of each change request in the
  # documents that the claim stored for the run of the queue `dispatch_run`
  # (`runs.run_documents`), `ref` nil for a grouped work item's place with none, `adapter`
  # nil for any but a grouped work item's; [] for none.
  # A run's sources have one `why` each, so the `why` tells a listed source from another
  # with the same collection and ref, as of another adapter. The documents are bytes, and
  # Postgres refuses a JSON text with the escape of a NUL, so they are decoded here.
  defp listed(%DispatchRun{id: id}) do
    documents =
      Repo.one(
        from r in Apiary.Runs.Run, where: r.dispatch_run_id == ^id, select: r.run_documents
      )

    with documents when is_binary(documents) <- documents,
         {:ok, %{"change_requests" => changes}} when is_list(changes) <- Jason.decode(documents) do
      for %{"why" => why, "collection" => collection} = change <- changes,
          do: {why, collection, change["ref"], change["write_path"], change["adapter"]}
    else
      _none -> []
    end
  end

  @doc false
  # places/2 is the target id of each folder of the run of the queue `dispatch_run`, by
  # the folder's name: the working folder ".", of the run's target `target_id`, and the
  # folder of each change request that the run lists (`folders/1`). A folder with no
  # target has none.
  @spec places(DispatchRun.t(), Ecto.UUID.t() | nil) :: %{String.t() => Ecto.UUID.t()}
  def places(%DispatchRun{} = dispatch_run, target_id) do
    folders =
      for %{target_id: id} = folder <- folders(dispatch_run), id != nil, do: {folder.name, id}

    Map.new(if(target_id, do: [{".", target_id} | folders], else: folders))
  end

  # unwritable/1 is the id of the change request that a run that ended
  # `change_request_unwritable` could not write to: the one a member named for it, else
  # the one its work item was taken in from; nil for none.
  @spec unwritable(DispatchRun.t()) :: Ecto.UUID.t() | nil
  def unwritable(%DispatchRun{} = dispatch_run) do
    case sources(dispatch_run) do
      [] -> nil
      sources -> sources |> List.keyfind(:named, 0, List.first(sources)) |> elem(1)
    end
  end

  @doc false
  # writes_default_ref?/1 is whether the `write_path` of `change_request` is the latest
  # `default_ref` of its collection, the live one of its organisation and adapter with its
  # `collection` ref (`Apiary.Adapters.Collection`): a run may not push there, so Take in
  # refuses such a change request as the claim does. False where that collection has no
  # `default_ref`, and for a change request with no `write_path`.
  @spec writes_default_ref?(ChangeRequests.ChangeRequest.t()) :: boolean
  def writes_default_ref?(%ChangeRequests.ChangeRequest{write_path: path} = change_request)
      when is_binary(path) do
    Repo.exists?(
      from s in Collection,
        where:
          s.organisation_id == ^change_request.organisation_id and
            s.adapter_id == ^change_request.adapter_id and
            s.external_ref == ^change_request.collection and is_nil(s.ended_at) and
            s.default_ref == ^path
    )
  end

  def writes_default_ref?(%ChangeRequests.ChangeRequest{}), do: false

  @doc false
  # sources/1 is `{why, id}` of each change request of the run of the queue (the moduledoc).
  @spec sources(DispatchRun.t()) :: [{:source | :named, Ecto.UUID.t()}]
  def sources(%DispatchRun{work_item_id: work_item_id, named_change_request_id: named}) do
    source =
      if work_item_id,
        do:
          Repo.one(
            from w in WorkItem, where: w.id == ^work_item_id, select: w.source_change_request_id
          )

    [{:source, source}, {:named, named}]
    |> Enum.reject(fn {_why, id} -> is_nil(id) end)
    |> Enum.uniq_by(fn {_why, id} -> id end)
  end

  # The change `id` for why it is a source, `:left_out` for a source the run does not list
  # (the moduledoc). `level` is the run's level with the start of the places of the
  # workspace's runs (`place_prefix/1`), which the claim reads once.
  defp why_change(%DispatchRun{named_change_request_id: id} = run, :source, id, t, c, level),
    do: why_change(run, :named, id, t, c, level)

  defp why_change(dispatch_run, :source, id, target, collection, {level, prefix}) do
    pushes? = pushes?(dispatch_run, level)

    cond do
      Repo.exists?(
        from c in ChangeRequests.ChangeRequest, where: c.id == ^id and c.origin == :run
      ) ->
        :left_out

      change = change(dispatch_run, id, target, collection, pushes? && prefix) ->
        change

      pushes? ->
        nil

      true ->
        :left_out
    end
  end

  defp why_change(dispatch_run, :named, id, target, collection, {:write, prefix}) do
    if taken_in_elsewhere?(dispatch_run, id),
      do: nil,
      else: change(dispatch_run, id, target, collection, prefix)
  end

  defp why_change(_dispatch_run, :named, _id, _target, _collection, _level), do: nil

  # Whether a work item other than the run's was taken in from the change request `id`.
  defp taken_in_elsewhere?(%DispatchRun{work_item_id: work_item_id}, id) do
    query = from w in WorkItem, where: w.source_change_request_id == ^id
    query = if work_item_id, do: from(w in query, where: w.id != ^work_item_id), else: query
    Repo.exists?(query)
  end

  # Whether a run at `level` pushes: a `write` run other than a start run
  # (`Apiary.Stages.start_run?/1`).
  defp pushes?(dispatch_run, level),
    do: level == :write and not Apiary.Stages.start_run?(dispatch_run)

  # `prefix` is the start of the places of the workspace's runs (`place_prefix/1`) for a
  # run that pushes, false or nil for one that does not.
  defp change(dispatch_run, id, %{} = target, {_collection, _connection, adapter}, prefix) do
    with {row, collection, connection} <- row(dispatch_run, id, adapter, prefix),
         place when place != nil <- place(target, {collection, connection, adapter}) do
      %{
        collection: row.collection,
        ref: row.external_ref,
        write_path: row.write_path,
        base_ref: row.base_ref,
        place: place
      }
    end
  end

  defp change(_dispatch_run, _id, _target, _collection, _prefix), do: nil

  # The row of the change request `id` with its collection and connection, nil where the
  # run may not list it; for a run that pushes (`prefix` a string), nil also where it may
  # not push to it (the moduledoc).
  defp row(%DispatchRun{organisation_id: organisation_id} = run, id, adapter, prefix) do
    query =
      from [c, s, n] in placed(organisation_id, run.workspace_id, id, prefix),
        where: c.adapter_id == ^adapter.id,
        select: {struct(c, ^fields()), s, n}

    Repo.one(query)
  end

  # The change request `id` of the organisation `organisation_id`, with its live
  # collection assigned to the workspace `workspace_id` and its own target, on a connected
  # connection, bound in that order: what a claim checks of it but the run's target and
  # adapter (the moduledoc). With `prefix`, the start of the places of the workspace's runs
  # (`place_prefix/1`), also what a push needs; false or nil for a run that does not push.
  defp placed(organisation_id, workspace_id, id, prefix) do
    query =
      from c in ChangeRequests.in_workspace_query(workspace_id),
        join: s in Collection,
        on:
          s.organisation_id == c.organisation_id and s.adapter_id == c.adapter_id and
            s.external_ref == c.collection and is_nil(s.ended_at),
        join: n in Connection,
        on: n.id == s.connection_id and n.state == :connected,
        where: c.id == ^id and c.organisation_id == ^organisation_id,
        where: c.origin == :seen,
        where: not is_nil(c.write_path),
        where: s.workspace_id == ^workspace_id,
        where: s.target_collection_external_ref == s.external_ref

    if is_binary(prefix),
      do:
        from([c, s] in query,
          where: c.state == :open,
          where: is_nil(c.base_ref) or c.base_ref != c.write_path,
          where: not like(c.write_path, ^(prefix <> "%")),
          where: is_nil(s.default_ref) or s.default_ref != c.write_path
        ),
      else: query
  end

  # The live collections assigned to the workspace `workspace_id` that are their own
  # target, on a connected connection, bound in that order.
  defp workspace_collection(workspace_id) do
    from s in Collection,
      join: n in Connection,
      on: n.id == s.connection_id and n.state == :connected,
      where: s.workspace_id == ^workspace_id and is_nil(s.ended_at),
      where: s.target_collection_external_ref == s.external_ref
  end

  # The start of every run's place in the workspace `workspace_id`
  # (`Apiary.Lingo.Domain.write_place_prefix/1`).
  defp place_prefix(workspace_id) do
    Apiary.Organisations.Workspace
    |> Repo.get(workspace_id)
    |> Apiary.Lingo.Domain.write_place_prefix()
  end

  @doc false
  # writable?/2 is whether a run of `work_item` that names the change request
  # `change_request` may push to it, as far as it can be told before the run: what its
  # claim checks (`form/4`) but the run's access level, its target, its place and the
  # collection of its work entry, which the claim alone knows. The caller checks the level
  # that the run's workflow declares (`Apiary.Stages.declared_access/2`); the claim checks
  # it all again.
  @spec writable?(ChangeRequests.ChangeRequest.t(), WorkItem.t()) :: boolean
  def writable?(%ChangeRequests.ChangeRequest{id: id}, %WorkItem{} = work_item),
    do:
      Repo.exists?(
        placed(
          work_item.organisation_id,
          work_item.workspace_id,
          id,
          place_prefix(work_item.workspace_id)
        )
      )

  defp fields, do: [:id, :collection, :external_ref, :write_path, :base_ref]

  # Where the change request of `collection` is for a run with the target `target`: one
  # place by the ref and the address alike, or two by both; nil where they differ in one.
  defp place(target, {%Collection{} = collection, _connection, _adapter} = place) do
    same_ref? = target.collection_external_ref == collection.external_ref

    same_address? =
      {target.system, target.path} == {collection.target_system, collection.target_path}

    cond do
      same_ref? and same_address? -> :target
      same_ref? or same_address? -> nil
      is_binary(collection.target_system) and is_binary(collection.target_path) -> place
      true -> nil
    end
  end
end

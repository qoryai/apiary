defmodule Apiary.Runs.RunCredentials do
  # The credential entries of a run (`Apiary.Runs.RunCredential`), recorded at its claim
  # (`Apiary.Dispatches.Handover`) and read for its run configuration
  # (`Apiary.Policy.ComposedConfiguration`) and its secrets request
  # (`Apiary.Runs.SecretsRequest`).
  #
  # ## The work entry
  #
  # `form_work/4` forms the run's work entry, `work-1`, from what the claim read, without
  # a lock: a collection that can change the run's target, the connection through which
  # it came, and its adapter's apply items (`Apiary.Nodes.Node`'s `source_apply`).
  #
  #   * A run with a work item takes a matching collection: one assigned to the run's
  #     workspace, whose adapter's latest start said its collections have targets
  #     (`Apiary.Nodes.Node`'s `targets`), and whose target system and path equal the
  #     run's target. A collection of an adapter that did not say so never counts, even
  #     when its target equals the run's, as a tracker's collection's may. So the claim
  #     never requests a forge's credential from a tracker's adapter. The harness walk
  #     reads the target's file from the same collection (`target_collection/4`). Of the
  #     matching collections, the run takes one that is live and on a connected connection
  #     before one that is not; then its ticket's collection (`Apiary.Sources.Item`)
  #     before another; then the oldest, by `inserted_at`, then by id. A deleted adapter's
  #     collection still matches: its connection ended with the adapter, so the run ends
  #     `target_access_gone`, and its stop cause shows that integration.
  #
  #   * No entry, and the run runs as before: a run with no target, no collection (no
  #     matching one for a run with a work item), or an adapter whose latest start
  #     declared no apply items.
  #   * The run ends `target_access_gone`: the collection ended, or its connection is not
  #     connected, or the target path is one the templates refuse
  #     (`Apiary.Integrations.ApplyTemplates.fill/2`).
  #   * The run ends `write_without_work_item`: its access level is `write` and it has no
  #     work item, or one whose place has no name, so it has no branch to limit its push.
  #     A `write-no-push` run forms a read `work-1` with no work item.
  #   * Else the entry: the apply items filled with the run's target path, exactly as the
  #     adapter wrote it, a filled path that repeats an earlier one of its item left out;
  #     the collection's id and ref, with that path, as its resource; and access `:read`,
  #     whatever the run's access level: the run's sessions get a read credential. No item
  #     has `"push_refs"`: a list that the adapter's template has is dropped.
  #
  # ## The entries of an Explore run
  #
  # `form_destinations/1` forms the work entries of an Explore run, in place of the
  # target's `work-1`: one read entry for each connection through which a destination of
  # the run's workspace came (`Apiary.Targets.destinations/1`), named `work-1`, `work-2`
  # and on, in the order of each connection's oldest destination. A destination counts
  # where its collection is live, its connection is connected, and its adapter said its
  # collections have targets and declared apply items. The entry's resources are those
  # destinations, by path, and its apply items are its adapter's, filled for every
  # destination as the integration contract says for a run with no target
  # (`explore_apply/2`). A destination whose path the templates refuse ends the run
  # `target_access_gone`. A connection whose entry would need more than the 16 apply items
  # an entry takes (`run-configuration.schema.json`) gets none. A write Explore run's
  # push entry comes from its target's work entry, formed as for any run, and not stored.
  #
  # ## The push entry
  #
  # `push_from/3` forms the run's push entry, `push-1`, from its work entry: the same
  # connection, adapter, resource and filled apply items, with purpose `:push` and access
  # `:write`, and `"push_refs"` on each apply item: the paths that the workspace type gives
  # for the run's `write_place` (`Apiary.Lingo.Domain.write_paths/2`), in software the
  # branch `refs/heads/qory/` and the name of the work item's place, the one branch Forager's
  # push proxy lets the run push. Only a run whose access level is `write` has one: a `read` run and a
  # `write-no-push` run have the work entry alone. Only Forager's push proxy gets the push
  # entry's value; the run's sessions get the work entry's.
  #
  # ## The entries of the change requests
  #
  # `change_request_entries/7` is what the change requests of a run
  # (`Apiary.Dispatches.WritableChanges`) add to its entries, for that run alone. Where
  # the run may push to them, each change request has the paths that the workspace type
  # gives for two places: its `write_path`, and the place that qory pushes the work to when
  # a push to `write_path` fails, which the type gives from the run's `write_place` ref and
  # qory's name for the change request (`folder_name/1`,
  # `Apiary.Lingo.Domain.fallback_place/3`): in software the ref, `-` and the name, and
  # `refs/heads/` before each path. A grouped work item's place that starts as every run's
  # place does has no fallback place: qory pushes there alone. Where it may not,
  # they add no ref, and only the work entries that let the run check them out.
  #
  #   * A change request of the run's target has its refs on `push-1`, after the branch of
  #     the work item: there is one push entry for a place, since the gateway refuses two.
  #   * One of another collection gives the run that collection's work entry and push
  #     entry, `work-2` and `push-2`, formed as `work-1` and `push-1` are, through that
  #     collection's connection, the push entry with the refs of its change requests alone;
  #     the work entry alone where the run may not push. A third collection would have
  #     `work-3` and `push-3`. After an Explore run's work entries, the numbers go on from
  #     the last of them.
  #
  # The run ends `change_request_unwritable` where a ref is one Forager does not take
  # (`Apiary.Secrets.Sealing.push_refs?/1`), where the templates refuse the collection's
  # path, or where the items of two work entries claim one host in a way the gateway
  # refuses (`overlap?/1`).
  #
  # ## The harness entries
  #
  # `form_harness/2` forms the run's harness entries, `harness-1` to `harness-5`, from the
  # links its harness walk resolved (`Apiary.Harnesses.entries/1`), in that order: one
  # entry per link of the run's organisation, one per resource of a link through an
  # assignment. Each entry is read only, under the link's grant (`grant_id`, no
  # connection), and takes its adapter's apply items (`Apiary.Nodes.Node`'s
  # `source_apply`):
  #
  #   * a path with `{target.path}` is filled with each resource's path, as the adapter
  #     resolved it (`Apiary.Integrations.ApplyTemplates.fill/2`), the paths of all its
  #     resources in one item, each once; where one of its resources has no path, the
  #     item has no `paths`, so it covers every path of its hosts;
  #   * only the items whose hosts are all in the run's `stack_hosts` are kept, since only
  #     the stack proxy sets a harness credential, on those hosts alone.
  #
  # A link whose adapter is gone or declares no apply items, or keeps no item, gets no
  # entry. The entries are refused, and the run does not start, when a resource's path is
  # one the templates refuse (`:path_refused`), an item gets more than 32 paths
  # (`:too_many_paths`), or two entries have items on one host that overlap or have no
  # paths (`:overlap`), which the gateway refuses (`run-configuration.schema.json`). So,
  # without the adapters' paths, a run has one link per forge host.
  #
  # The claim writes the entries with their run (`insert!/2`), once. `work/1`, `push/1`,
  # `others/1` and `harness/1` read them back for the run's documents and its secrets
  # request.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches.{DispatchRun, WritableChanges}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Integrations.ApplyTemplates
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.Runs.{Run, RunCredential}
  alias Apiary.Secrets.Sealing
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.WorkItem

  @work_name "work-1"
  @harness_prefix "harness-"
  # The most paths of an item (`run-configuration.schema.json`, `credential_paths`).
  @max_paths 32
  @push_name "push-1"

  @doc false
  # form_work/4 is the work entry of the run of the queue `dispatch_run`, whose work item
  # is `work_item` (nil for none), whose target is `target` (`%{system:, path:}`,
  # nil for none) and whose access level is `level`, as the claim computed it for the
  # run's documents (`run_access/1`), else read now: `{:ok, entry}`, not yet stored,
  # `{:ok, nil}` for none, or `{:end, :target_access_gone}` (the moduledoc).
  @spec form_work(DispatchRun.t(), WorkItem.t() | nil, map | nil, atom | nil) ::
          {:ok, RunCredential.t() | nil} | {:end, :target_access_gone | :write_without_work_item}
  def form_work(dispatch_run, work_item, target, level \\ nil)

  def form_work(%DispatchRun{}, _work_item, nil, _level), do: {:ok, nil}

  def form_work(%DispatchRun{} = dispatch_run, work_item, %{path: _path} = target, level),
    do:
      work_from(
        dispatch_run,
        work_item,
        collection(dispatch_run, work_item, target),
        target,
        level
      )

  @doc false
  # work_collection/3 is the collection the work entry of the run of the queue
  # `dispatch_run` comes from, `{collection, connection, adapter}`, nil for none (the
  # moduledoc), read once, without a lock, for `work_from/5`. Nil, with no query, for a
  # run with no target, which has no work entry.
  @spec work_collection(DispatchRun.t(), WorkItem.t() | nil, map | nil) ::
          {Collection.t(), Connection.t(), Node.t()} | nil
  def work_collection(%DispatchRun{}, _work_item, nil), do: nil

  def work_collection(%DispatchRun{} = dispatch_run, work_item, target),
    do: collection(dispatch_run, work_item, target)

  @doc false
  # work_from/5 is `form_work/4` for the collection `work_collection/3` read.
  @spec work_from(
          DispatchRun.t(),
          WorkItem.t() | nil,
          {Collection.t(), Connection.t(), Node.t()} | nil,
          map | nil,
          atom | nil
        ) ::
          {:ok, RunCredential.t() | nil} | {:end, :target_access_gone | :write_without_work_item}
  def work_from(dispatch_run, work_item, collection, target, level \\ nil)

  def work_from(%DispatchRun{}, _work_item, _collection, nil, _level), do: {:ok, nil}

  def work_from(%DispatchRun{} = dispatch_run, work_item, collection, %{path: path}, level) do
    level = level || run_access(dispatch_run)

    case collection do
      nil ->
        {:ok, nil}

      {_collection, _connection, %Node{source_apply: nil}} ->
        {:ok, nil}

      {%Collection{ended_at: %DateTime{}}, _connection, _adapter} ->
        {:end, :target_access_gone}

      {_collection, %Connection{state: state}, _adapter} when state != :connected ->
        {:end, :target_access_gone}

      {collection, connection, adapter} ->
        with :ok <- branch(level, work_item),
             {:ok, apply} <- fill(adapter, path) do
          place = {collection, connection, adapter}
          {:ok, entry(dispatch_run, @work_name, place, path, apply)}
        end
    end
  end

  # A write run needs the name of the work item's place, which its branch has (`push_from/3`).
  defp branch(:write, %WorkItem{place_name: name}) when is_binary(name), do: :ok
  defp branch(:write, _work_item), do: {:end, :write_without_work_item}
  defp branch(_level, _work_item), do: :ok

  defp fill(adapter, path) do
    case ApplyTemplates.fill(adapter.source_apply, path) do
      {:ok, apply} -> {:ok, apply}
      {:error, :path_refused} -> {:end, :target_access_gone}
    end
  end

  @doc false
  # reach/3 is how the run's work entry reaches its target, from the collection
  # `form_work/4` takes: `{:gone, adapter}` for a collection that ended or a connection
  # not connected, `{:path_refused, adapter}` for a target path its adapter's apply items
  # do not take, else `{:reaches, adapter}`; nil for no collection. Read without a lock,
  # for the text of why a run ended `target_access_gone` (`Apiary.Stages.StopCause`).
  @spec reach(DispatchRun.t(), WorkItem.t() | nil, map | nil) ::
          {:gone | :path_refused | :reaches, Node.t()} | nil
  def reach(%DispatchRun{} = dispatch_run, work_item, %{path: path} = target) do
    case collection(dispatch_run, work_item, target) do
      nil ->
        nil

      {%Collection{ended_at: %DateTime{}}, _connection, adapter} ->
        {:gone, adapter}

      {_collection, %Connection{state: state}, adapter} when state != :connected ->
        {:gone, adapter}

      {_collection, _connection, %Node{source_apply: nil} = adapter} ->
        {:reaches, adapter}

      {_collection, _connection, adapter} ->
        {filled(adapter, path), adapter}
    end
  end

  def reach(%DispatchRun{}, _work_item, _target), do: nil

  defp filled(adapter, path) do
    case ApplyTemplates.fill(adapter.source_apply, path) do
      {:ok, _apply} -> :reaches
      {:error, :path_refused} -> :path_refused
    end
  end

  # The collection the run's work entry comes from, with its connection and adapter: for
  # a run with a work item the matching collection it takes, whether or not the run
  # builds its environment image (the moduledoc). Nil where there is none.
  defp collection(%DispatchRun{} = dispatch_run, %WorkItem{} = work_item, target),
    do:
      target_collection(
        dispatch_run.organisation_id,
        dispatch_run.workspace_id,
        work_item,
        target
      )

  defp collection(%DispatchRun{}, _work_item, _target), do: nil

  @doc false
  # target_collection/4 is the collection of `target` in the workspace `workspace_id` of
  # the organisation `organisation_id` that a run of `work_item` (nil for none) takes,
  # `{collection, connection, adapter}`, nil for none: the work entry's (the moduledoc)
  # and the harness walk's (`Apiary.Harnesses.Walk`), so both read the same collection.
  # The collection has the target's system and path, and its adapter said its
  # collections have targets. Live on a connected connection first,
  # then the work item's ticket's, then the oldest. Nil for a target with no address.
  @spec target_collection(Ecto.UUID.t(), Ecto.UUID.t(), WorkItem.t() | nil, map) ::
          {Collection.t(), Connection.t(), Node.t()} | nil
  def target_collection(organisation_id, workspace_id, work_item, %{system: system, path: path})
      when is_binary(system) and is_binary(path) do
    from([c, n, a] in with_adapter(),
      where:
        c.organisation_id == ^organisation_id and c.workspace_id == ^workspace_id and
          c.target_system == ^system and c.target_path == ^path and a.targets == true,
      order_by: [desc: is_nil(c.ended_at) and n.state == :connected]
    )
    |> ticket_first(work_item)
    |> order_by_age()
    |> Repo.one()
  end

  def target_collection(_organisation_id, _workspace_id, _work_item, _target), do: nil

  defp with_adapter do
    from c in Collection,
      join: n in Connection,
      on: n.id == c.connection_id,
      join: a in Node,
      on: a.id == c.adapter_id,
      select: {c, n, a}
  end

  # The run's ticket's collection before any other, where the work item has a ticket.
  defp ticket_first(query, %WorkItem{item_id: item_id}) when is_binary(item_id) do
    from [c] in query,
      left_join: i in Item,
      on: i.collection_id == c.id and i.id == ^item_id,
      order_by: [desc: not is_nil(i.id)]
  end

  defp ticket_first(query, _work_item), do: query

  defp order_by_age(query),
    do: from([c] in query, order_by: [asc: c.inserted_at, asc: c.id], limit: 1)

  defp entry(dispatch_run, name, {collection, connection, adapter}, path, apply) do
    %RunCredential{
      organisation_id: dispatch_run.organisation_id,
      workspace_id: dispatch_run.workspace_id,
      connection_id: connection.id,
      adapter_id: adapter.id,
      name: name,
      purpose: :work,
      access: :read,
      resources: [
        %{
          "collection_id" => collection.id,
          "external_ref" => collection.external_ref,
          "path" => path
        }
      ],
      apply: Enum.map(apply, &(&1.values |> Map.new() |> Map.delete("push_refs"))),
      placeholders: nil
    }
  end

  # The most apply items of an entry (`run-configuration.schema.json`, `host_credential`).
  @max_items 16

  @doc false
  # form_destinations/1 is the work entries of the Explore run of the queue
  # `dispatch_run`, not yet stored: one read entry for each connection through which a
  # destination of its workspace came, `[]` for none (the moduledoc). A destination whose
  # path the apply templates of its adapter refuse ends the run `target_access_gone`
  # (`refused_destination/1`). Read once, without a lock, at the claim.
  @spec form_destinations(DispatchRun.t()) :: [RunCredential.t()] | {:end, :target_access_gone}
  def form_destinations(%DispatchRun{} = dispatch_run) do
    rows = destination_rows(dispatch_run)

    if Enum.any?(rows, &refused?/1) do
      {:end, :target_access_gone}
    else
      rows
      |> Enum.map(fn {_collection, connection, _adapter} -> connection.id end)
      |> Enum.uniq()
      |> Enum.map(fn id -> for {_c, %Connection{id: ^id}, _a} = row <- rows, do: row end)
      |> Enum.flat_map(&destinations_entry(dispatch_run, &1))
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, n} -> %{entry | name: "work-#{n}"} end)
    end
  end

  @doc false
  # refused_destination/1 is the first destination that `form_destinations/1` reads for
  # the run of the queue `dispatch_run` whose path the apply templates of its adapter
  # refuse: `{path, adapter}`; nil for none. Read without a lock, for the text of why an
  # Explore run ended `target_access_gone` (`Apiary.Stages.StopCause`).
  @spec refused_destination(DispatchRun.t()) :: {String.t(), Node.t()} | nil
  def refused_destination(%DispatchRun{} = dispatch_run) do
    case Enum.find(destination_rows(dispatch_run), &refused?/1) do
      {collection, _connection, adapter} -> {collection.target_path, adapter}
      nil -> nil
    end
  end

  # The live destinations of the run's workspace on connected connections of adapters
  # with apply templates, oldest first.
  defp destination_rows(dispatch_run) do
    from([c, n, a] in with_adapter(),
      where:
        c.organisation_id == ^dispatch_run.organisation_id and
          c.workspace_id == ^dispatch_run.workspace_id,
      where: not is_nil(c.target_collection_external_ref) and is_nil(c.ended_at),
      where: n.state == :connected and a.targets == true and not is_nil(a.source_apply),
      order_by: [asc: c.inserted_at, asc: c.id]
    )
    |> Repo.all()
  end

  defp refused?({%Collection{target_path: nil}, _connection, _adapter}), do: false

  defp refused?({collection, _connection, adapter}),
    do:
      ApplyTemplates.fill(adapter.source_apply, collection.target_path) == {:error, :path_refused}

  # The read entry over the destinations `rows` of one connection, in a list, `[]` where
  # its apply items come to none or to more than an entry takes.
  defp destinations_entry(dispatch_run, [{_collection, connection, adapter} | _] = rows) do
    collections =
      rows
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort_by(
        &{is_nil(&1.target_path), &1.target_path, &1.target_collection_external_ref}
      )

    apply = explore_apply(adapter.source_apply, Enum.map(collections, & &1.target_path))

    if apply == [] or length(apply) > @max_items do
      []
    else
      [
        %RunCredential{
          organisation_id: dispatch_run.organisation_id,
          workspace_id: dispatch_run.workspace_id,
          connection_id: connection.id,
          adapter_id: adapter.id,
          name: nil,
          purpose: :work,
          access: :read,
          resources:
            for(
              collection <- collections,
              do: %{
                "collection_id" => collection.id,
                "external_ref" => collection.external_ref,
                "path" => collection.target_path
              }
            ),
          apply: Enum.map(apply, &(&1 |> ordered_map() |> Map.delete("push_refs"))),
          placeholders: nil
        }
      ]
    end
  end

  @doc false
  # explore_apply/2 is the apply items of a read entry of an Explore run, from an
  # adapter's apply items `items` and the paths `paths` of the destinations the entry
  # covers, nil for one with no address, as the integration contract's `$defs/apply`
  # (`description.schema.json`) fills them for a run with no target:
  #
  #   * each template of an item is filled for every path in turn, one template after
  #     another; a template without `{target.path}` gives its one path, and a destination
  #     with no address fills no other template;
  #   * on each host of an item, the items that share the host, `scheme`, `username`,
  #     `header` and `methods` (the same methods in any order, or none in both) are a
  #     group. A path is dropped where, on every host of its item, another path of the
  #     group covers it (`covers?/2`) or an equal path comes before it: of an earlier item,
  #     else earlier in its item. Covered on some hosts only, it stays, and the adapter
  #     refuses the call;
  #   * the paths left of each item are put into items of at most 32, in their order. An
  #     item whose paths are all dropped goes; an item with no `paths` stays as it is.
  @spec explore_apply([map], [String.t() | nil]) :: [map]
  def explore_apply(items, paths) when is_list(items) and is_list(paths) do
    filled =
      for item <- items do
        case item do
          %{"paths" => templates} ->
            for template <- templates,
                path <- paths,
                filled = fill_one(template, path),
                do: filled

          _every_path ->
            nil
        end
      end

    groups =
      for {item, i} <- Enum.with_index(items),
          host <- item["hosts"],
          {path, k} <- Enum.with_index(Enum.at(filled, i) || []),
          reduce: %{} do
        groups -> Map.update(groups, group(item, host), [{i, k, path}], &[{i, k, path} | &1])
      end
      |> Map.new(fn {key, entries} -> {key, Enum.reverse(entries)} end)

    items
    |> Enum.zip(filled)
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {{item, nil}, _i} ->
        [item]

      {{item, paths}, i} ->
        paths
        |> Enum.with_index()
        |> Enum.reject(fn {path, k} ->
          Enum.all?(item["hosts"], &dropped?(groups[group(item, &1)], i, k, path))
        end)
        |> Enum.map(&elem(&1, 0))
        |> Enum.chunk_every(@max_paths)
        |> Enum.map(&Map.put(item, "paths", &1))
    end)
  end

  defp fill_one(template, path) do
    cond do
      not String.contains?(template, "{target.path}") -> template
      is_binary(path) -> String.replace(template, "{target.path}", path)
      true -> nil
    end
  end

  defp group(item, host),
    do:
      {host, item["scheme"], item["username"], item["header"],
       item["methods"] && Enum.sort(item["methods"])}

  # Whether the path `path` at `k` of the item at `i` is dropped in its group `entries`
  # on one host: another path covers it, or an equal path comes first.
  defp dropped?(entries, i, k, path) do
    Enum.any?(entries, fn {_i, _k, other} -> other != path and covers?(other, path) end) or
      Enum.find(entries, fn {_i, _k, other} -> other == path end) != {i, k, path}
  end

  @doc false
  # covers?/2 is whether the path pattern `entry` covers `other`: every request path that
  # `other` matches, `entry` matches too, as Forager's `CoversPath` decides it for paths
  # with no segment `{}`, which no filled path has (a target path has no `{` or `}`). That
  # is an equal path, or an `entry` that ends with `*` whose part before it starts
  # `other`, without its own `*`.
  @spec covers?(String.t(), String.t()) :: boolean
  def covers?(entry, other) do
    case String.split_at(entry, -1) do
      _equal when entry == other -> true
      {prefix, "*"} -> String.starts_with?(String.trim_trailing(other, "*"), prefix)
      _other -> false
    end
  end

  @doc false
  # push_from/3 is the push entry of a run whose work entry is `work` (`form_work/4`), whose
  # access level is `level` and which may write the paths `paths`, those of its
  # `write_place` (`Apiary.Lingo.Domain.write_paths/2`): `work`'s entry with the name
  # `push-1`, purpose `:push`, access `:write` and, on each apply item, `"push_refs"`:
  # `paths`. The adapter's call has no branch: Forager's push proxy refuses (403) a push to
  # any other ref. Nil for every level but `:write`, for no work entry, and for no paths, as
  # for a run with no work item, which `form_work/4` ends `write_without_work_item` before.
  @spec push_from(RunCredential.t() | nil, atom | nil, [String.t()] | nil) ::
          RunCredential.t() | nil
  def push_from(%RunCredential{} = work, :write, [_ | _] = paths),
    do: push_entry(work, @push_name, paths)

  def push_from(_work, _level, _paths), do: nil

  # The push entry `name` of the work entry `work`, whose run may push the refs `refs`.
  defp push_entry(%RunCredential{} = work, name, refs) do
    %RunCredential{
      work
      | name: name,
        purpose: :push,
        access: :write,
        apply: Enum.map(work.apply, &Map.put(&1, "push_refs", refs))
    }
  end

  @doc false
  # change_request_entries/7 is the push entry of the run of the queue `dispatch_run`, its
  # `push-1` (`push_from/3`, nil for none) with the refs of the change requests
  # `changes` that are of the run's target, and the entries of those of other collections,
  # `work-2` and `push-2` on (the moduledoc): `{:ok, push, others}`, not yet stored, or
  # `{:end, :change_request_unwritable}`. `work` is the run's work entry, or an Explore
  # run's work entries (`form_destinations/1`). `push?` is
  # whether the run may push to the change requests: false adds no ref and no push entry.
  # `workspace` gives the paths of a place, and `place` is the run's `write_place`.
  # A collection whose adapter declared no apply items has no entries, as a run's target
  # then has none.
  @spec change_request_entries(
          DispatchRun.t(),
          %Apiary.Organisations.Workspace{},
          %{ref: String.t()} | nil,
          RunCredential.t() | [RunCredential.t()] | nil,
          RunCredential.t() | nil,
          [WritableChanges.change()],
          boolean
        ) ::
          {:ok, RunCredential.t() | nil, [RunCredential.t()]}
          | {:end, :change_request_unwritable}
  def change_request_entries(%DispatchRun{}, _workspace, _place, _work, push, [], _push?),
    do: {:ok, push, []}

  def change_request_entries(dispatch_run, workspace, place, work, push, changes, push?) do
    paths = &refs(&1, workspace, place)
    {here, elsewhere} = Enum.split_with(changes, &(&1.place == :target))

    push =
      if push && push?,
        do: push_entry(push, push.name, Enum.uniq(push_refs(push) ++ paths.(here))),
        else: push

    first = max(length(List.wrap(work)), 1) + 1

    with {:ok, others} <- other_entries(dispatch_run, paths, elsewhere, push?, first),
         true <- Enum.all?(List.wrap(push) ++ others, &pushable?/1),
         works = for(%{purpose: :work} = entry <- List.wrap(work) ++ others, do: entry.apply),
         false <- overlap?(works) do
      {:ok, push, others}
    else
      _refused -> {:end, :change_request_unwritable}
    end
  end

  # The entries of the change requests `changes`, one work entry for each collection, and
  # one push entry where `push?`, numbered from `first`.
  defp other_entries(dispatch_run, paths, changes, push?, first) do
    changes
    |> Enum.group_by(fn %{place: {collection, _connection, _adapter}} -> collection.id end)
    |> Map.values()
    |> Enum.with_index(first)
    |> Enum.reduce_while({:ok, []}, fn {[%{place: place} | _] = changes, n}, {:ok, done} ->
      {%Collection{target_path: path}, _connection, adapter} = place

      case adapter.source_apply && ApplyTemplates.fill(adapter.source_apply, path) do
        nil ->
          {:cont, {:ok, done}}

        {:ok, apply} ->
          work = entry(dispatch_run, "work-#{n}", place, path, apply)

          push =
            if push?, do: [push_entry(work, "push-#{n}", Enum.uniq(paths.(changes)))]

          {:cont, {:ok, done ++ [work | List.wrap(push)]}}

        {:error, :path_refused} ->
          {:halt, :path_refused}
      end
    end)
  end

  # The paths that a run whose `write_place` is `place` may write for the change requests
  # `changes`, as the workspace type gives them (`Apiary.Lingo.Domain.write_paths/2`).
  defp refs(changes, workspace, place) do
    prefix = Apiary.Lingo.Domain.write_place_prefix(workspace)

    Enum.flat_map(changes, fn change ->
      fallback =
        if place && not qory_place?(change, prefix),
          do: [Apiary.Lingo.Domain.fallback_place(workspace, place.ref, folder_name(change))],
          else: []

      Enum.flat_map(
        [change.write_path | fallback],
        &Apiary.Lingo.Domain.write_paths(workspace, &1)
      )
    end)
  end

  # Whether `change` is a grouped work item's place that runs alone write: qory pushes
  # nothing to a fallback for it.
  defp qory_place?(%{why: :grouped, write_path: path}, prefix),
    do: String.starts_with?(path, prefix)

  defp qory_place?(_change, _prefix), do: false

  # The refs of the push entry `push`, one list on each of its apply items.
  defp push_refs(%RunCredential{apply: [%{"push_refs" => refs} | _items]}), do: refs

  defp pushable?(%RunCredential{purpose: :push} = push), do: Sealing.push_refs?(push_refs(push))
  defp pushable?(%RunCredential{}), do: true

  # The longest name before its digits, as qory cuts it.
  @name_slug 40

  @doc false
  # folder_name/1 is qory's name of the change request `change`, a map with its
  # `collection` and its `ref`: the folder where the run works on it, and the end of the
  # branch that qory pushes when a push to `write_path` fails. It is the two joined with
  # `-`, in lower case, each run of other characters than a to z and 0 to 9 one `-`, none
  # at the start, cut to 40 characters, none at the end; then `-` and the first 8
  # hexadecimal digits of the SHA-256 of the two with a NUL between them; the digits alone
  # where nothing is left of the two. Lower case is Go's `strings.ToLower`, one character
  # for one (`ascii_lower/1`). A grouped work item's place with no ref has its
  # `write_path` in the ref's stead, as qory names it.
  @spec folder_name(%{
          required(:collection) => String.t(),
          required(:ref) => String.t() | nil,
          optional(any) => any
        }) :: String.t()
  def folder_name(%{collection: collection, ref: nil, write_path: path}),
    do: folder_name(%{collection: collection, ref: path})

  def folder_name(%{collection: collection, ref: ref}) do
    slug =
      (collection <> "-" <> ref)
      |> String.to_charlist()
      |> Enum.map(&ascii_lower/1)
      |> List.to_string()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim_leading("-")
      |> String.slice(0, @name_slug)
      |> String.trim_trailing("-")

    <<digits::binary-size(4), _rest::binary>> = :crypto.hash(:sha256, [collection, 0, ref])
    digits = Base.encode16(digits, case: :lower)
    if slug == "", do: digits, else: slug <> "-" <> digits
  end

  # A character in lower case as Go's simple case mapping has it, where that gives a to z:
  # A to Z, the capital I with a dot above and the Kelvin sign. Any other character stays
  # as it is, and the name keeps none of them.
  defp ascii_lower(char) when char in ?A..?Z, do: char + 32
  defp ascii_lower(0x0130), do: ?i
  defp ascii_lower(0x212A), do: ?k
  defp ascii_lower(char), do: char

  @doc false
  # form_harness/2 is the harness entries of the run of the queue `dispatch_run`, whose
  # run configuration has `stack_hosts` (the moduledoc): `{:ok, entries}`, not yet stored,
  # `[]` for none, or `{:error, reason, at}`: `:path_refused` with `{:source, git}`, the
  # address of the source whose path the templates refuse; `:too_many_paths` with
  # `{:host, host}`, the first host of the item; or, with the host two items claim
  # (`conflict/1`): `:integration_overlap` with `{:host, host}` where the adapter's items
  # cause it, `:overlap` with `{:host, host}` where the entries of two links do, and
  # `:nested_sources` with `{:nested, host, first, second}` where two resources of one
  # assigned link nest, `first` and `second` the address of the first source each reads,
  # nil for none.
  @spec form_harness(DispatchRun.t(), [String.t()]) ::
          {:ok, [RunCredential.t()]}
          | {:error, :path_refused, {:source, String.t() | nil}}
          | {:error, :too_many_paths | :overlap | :integration_overlap, {:host, String.t()}}
          | {:error, :nested_sources, {:nested, String.t(), String.t() | nil, String.t() | nil}}
  def form_harness(%DispatchRun{} = dispatch_run, stack_hosts) when is_list(stack_hosts) do
    dispatch_run
    |> Apiary.Harnesses.entries()
    |> Enum.reduce_while({:ok, []}, fn link, {:ok, formed} ->
      case harness_apply(link, stack_hosts) do
        {:ok, nil} -> {:cont, {:ok, formed}}
        {:ok, {apply, fixed}} -> {:cont, {:ok, formed ++ [{link, apply, fixed}]}}
        {:error, _reason, _at} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, formed} ->
        claims =
          for {link, apply, fixed} <- formed,
              do: %{grant: link.link_id, items: apply, fixed: fixed}

        case conflict(claims) do
          nil ->
            {:ok, harness_rows(dispatch_run, Enum.map(formed, &Tuple.delete_at(&1, 2)))}

          {host, :integration} ->
            {:error, :integration_overlap, {:host, host}}

          {host, :accounts} ->
            {:error, :overlap, {:host, host}}

          {host, {:nested, m, n}} ->
            [first, second] = for i <- [m, n], do: formed |> Enum.at(i) |> elem(0) |> entry_git()
            {:error, :nested_sources, {:nested, host, first, second}}
        end

      error ->
        error
    end
  end

  defp harness_rows(dispatch_run, formed) do
    formed
    |> Enum.with_index(1)
    |> Enum.map(fn {{link, apply}, n} ->
      %RunCredential{
        organisation_id: dispatch_run.organisation_id,
        workspace_id: dispatch_run.workspace_id,
        connection_id: nil,
        grant_id: link.link_id,
        adapter_id: link.adapter_id,
        name: @harness_prefix <> Integer.to_string(n),
        purpose: :harness,
        access: :read,
        resources: link.resources,
        apply: apply,
        placeholders: nil
      }
    end)
  end

  @doc false
  # harness_items/2 is the apply items of an adapter's source role, `items`, that a run's
  # harness entry takes: those whose hosts are all in the run's `stack_hosts` (the
  # moduledoc). The run's walk refuses a source that only a dropped item would let the run
  # fetch (`Apiary.Harnesses.Walk`).
  @spec harness_items([map], [String.t()]) :: [map]
  def harness_items(items, stack_hosts),
    do: Enum.filter(items, fn %{"hosts" => hosts} -> Enum.all?(hosts, &(&1 in stack_hosts)) end)

  # The address of the first source the first resource of the harness entry `link` reads,
  # nil for none.
  defp entry_git(link), do: Enum.find_value(link.resources, &first_git/1)

  # The apply items of one harness entry, each a map in a run configuration's order of
  # members (the moduledoc), and the paths of the adapter's templates that no resource
  # fills (no `{target.path}`); nil for no item.
  defp harness_apply(link, stack_hosts) do
    case link.adapter_id && Repo.get(Node, link.adapter_id) do
      %Node{source_apply: [_ | _] = items, deleted_at: nil} ->
        items = harness_items(items, stack_hosts)

        fixed =
          for %{"paths" => [_ | _] = paths} <- items,
              path <- paths,
              not String.contains?(path, "{target.path}"),
              uniq: true,
              do: path

        items
        |> Enum.reduce_while({:ok, []}, fn item, {:ok, done} ->
          case harness_item(item, link.resources) do
            {:ok, item} -> {:cont, {:ok, done ++ [item]}}
            error -> {:halt, error}
          end
        end)
        |> case do
          {:ok, []} -> {:ok, nil}
          {:ok, apply} -> {:ok, {apply, fixed}}
          error -> error
        end

      _none ->
        {:ok, nil}
    end
  end

  # One template item for `resources`: its paths filled with each resource's path.
  defp harness_item(%{"paths" => templates} = item, resources) do
    filled? = Enum.any?(templates, &String.contains?(&1, "{target.path}"))

    cond do
      not filled? ->
        {:ok, ordered_map(item)}

      Enum.any?(resources, &is_nil(&1["path"])) ->
        {:ok, item |> Map.delete("paths") |> ordered_map()}

      true ->
        Enum.reduce_while(resources, {:ok, []}, fn resource, {:ok, all} ->
          case ApplyTemplates.fill([item], resource["path"]) do
            {:ok, [filled]} ->
              {:cont, {:ok, all ++ filled["paths"]}}

            {:error, :path_refused} ->
              {:halt, {:error, :path_refused, {:source, first_git(resource)}}}
          end
        end)
        |> case do
          {:ok, all} ->
            all = Enum.uniq(all)

            if length(all) > @max_paths,
              do: {:error, :too_many_paths, {:host, hd(item["hosts"])}},
              else: {:ok, item |> Map.put("paths", all) |> ordered_map()}

          error ->
            error
        end
    end
  end

  defp harness_item(item, _resources), do: {:ok, ordered_map(item)}

  # The address of the first source a resource reads, nil for none.
  defp first_git(resource) do
    Enum.find_value(List.wrap(resource["sources"]), fn
      %{"git" => git} when is_binary(git) -> git
      _source -> nil
    end)
  end

  defp ordered_map(item), do: item |> ApplyTemplates.ordered() |> Map.get(:values) |> Map.new()

  @doc false
  # overlap?/1 is whether two apply items of the harness entries whose items are `entries`
  # (one list of items each, each entry of a link of its own), of one entry or of two,
  # claim one host in a way the gateway refuses (`conflict/1`).
  @spec overlap?([[map]]) :: boolean
  def overlap?(entries),
    do: conflict(for(items <- entries, do: %{grant: nil, items: items, fixed: []})) != nil

  @doc false
  # conflict/1 is the first host that two apply items of the harness entries `entries`
  # claim in a way the gateway refuses, with who causes it, nil for none. Each entry is
  # `%{grant:, items:, fixed:}`: the id of its link, its apply items, and the paths of the
  # adapter's templates that no resource fills. As the gateway checks a run
  # configuration's harness credentials, each item is compared with every item before
  # it, of the same entry or of another, and on a host both claim, one of them has no
  # `paths`, or a path of one and a path of the other match one request. A path matches
  # whole, or up to a final `*` as a prefix, and a segment written `{}` matches one
  # segment that is not empty.
  #
  # `{host, :integration}` where the adapter's items cause it: two items of one entry, an
  # item with no paths (a resource the adapter resolved no path for), or a path that no
  # resource fills. Else, for two entries whose paths filled from resources match:
  # `{host, {:nested, m, n}}` for two entries of one link, the indexes of the earlier
  # entry and the later one, whose resources nest; `{host, :accounts}` for entries of two
  # links.
  @spec conflict([%{grant: term, items: [map], fixed: [String.t()]}]) ::
          {String.t(), :integration | :accounts | {:nested, integer, integer}} | nil
  def conflict(entries) do
    items =
      for {entry, n} <- Enum.with_index(entries), item <- entry.items do
        {item, entry, n}
      end
      |> Enum.with_index()

    Enum.find_value(items, fn {later, i} ->
      Enum.find_value(Enum.take(items, i), fn {earlier, _j} ->
        {item, _entry, _n} = later

        Enum.find_value(item["hosts"], fn host ->
          if host in elem(earlier, 0)["hosts"], do: claim_conflict(host, earlier, later)
        end)
      end)
    end)
  end

  # Two items, each with its entry and that entry's index, on `host`, which both claim.
  defp claim_conflict(host, {a, entry_a, m}, {b, entry_b, n}) do
    if pathless?(a) or pathless?(b) do
      {host, :integration}
    else
      meeting = for x <- a["paths"], y <- b["paths"], paths_meet?(x, y), do: {x, y}

      cond do
        meeting == [] ->
          nil

        m == n or Enum.any?(meeting, fn {x, y} -> x in entry_a.fixed or y in entry_b.fixed end) ->
          {host, :integration}

        not is_nil(entry_a.grant) and entry_a.grant == entry_b.grant ->
          {host, {:nested, m, n}}

        true ->
          {host, :accounts}
      end
    end
  end

  defp pathless?(item), do: item["paths"] in [nil, []]

  @doc false
  # paths_meet?/2 is whether two path patterns, or a pattern and a request path, match one
  # request path, as the gateway matches an apply item's paths (`conflict/1`).
  @spec paths_meet?(String.t(), String.t()) :: boolean
  def paths_meet?(a, b), do: meet?(pattern(a), pattern(b))

  # A pattern's segments, and whether it ends with `*`: the last segment is then the
  # prefix of a segment, after which anything may follow.
  defp pattern(path) do
    {path, star} =
      if String.ends_with?(path, "*"),
        do: {String.trim_trailing(path, "*"), true},
        else: {path, false}

    ["" | segments] = String.split(path, "/")
    {segments, star}
  end

  # Two last segments that each end with `*` meet where either is `{}` or one is a prefix
  # of the other. A last segment ending with `*` and a whole segment of the other pattern
  # meet where that segment matches a segment that starts with the prefix.
  defp meet?({[a], true}, {[b], true}),
    do: a == "{}" or b == "{}" or String.starts_with?(a, b) or String.starts_with?(b, a)

  defp meet?({[a], true}, {[b | _], _star}), do: prefix_meets?(a, b)
  defp meet?({[a | _], _star}, {[b], true}), do: prefix_meets?(b, a)
  defp meet?({[], false}, {[], false}), do: true

  defp meet?({[a | rest_a], star_a}, {[b | rest_b], star_b}) do
    segment_meets?(a, b) and meet?({rest_a, star_a}, {rest_b, star_b})
  end

  defp meet?(_a, _b), do: false

  # The prefix of a last segment that ends with `*`, and a whole segment pattern of the
  # other path.
  defp prefix_meets?("{}", segment), do: segment != ""
  defp prefix_meets?(_prefix, "{}"), do: true
  defp prefix_meets?(prefix, segment), do: String.starts_with?(segment, prefix)

  defp segment_meets?("{}", b), do: b != ""
  defp segment_meets?(a, "{}"), do: a != ""
  defp segment_meets?(a, b), do: a == b

  @doc false
  # run_access/1 is the access level of the run of the queue `dispatch_run`: its harness
  # walk's. With the workflow model, the lower of the walk's and the stage entry's, and
  # for a run of a stage that shares one run, the highest level of the stage's entries,
  # each no higher than its workflow resolves, and `:write` where that is
  # `:write_no_push` and its harness gives no workflow of the stage `:write`
  # (`Apiary.Stages.run_access/3`). A harness
  # that reads for every workflow keeps the run at `:read`, whatever its stage: a run with
  # no walk, and a run whose walk is the built-in harness of a test
  # work item (`Apiary.Harnesses.Builtin`), which reads only. The claim computes the level
  # once, for the run's documents and its work entry (`Apiary.Dispatches.Handover`), and
  # Cancel run reads it for a run the claim recorded no level for (`Apiary.Runs.Cancel`).
  # `list` is the process that the claim kept for a run of a process that starts besides
  # at take in, which has the walk's level, lowered by its first entry's `access`; nil
  # reads it now, for a caller that is no claim.
  @spec run_access(DispatchRun.t(), [map] | nil) :: :read | :write_no_push | :write

  def run_access(%DispatchRun{id: id} = dispatch_run, list \\ nil) do
    walk =
      Repo.one(
        from h in RunHarness,
          where: h.dispatch_run_id == ^id,
          select: %{level: h.access_level, origin: h.origin}
      )

    case walk do
      nil -> :read
      %{origin: :builtin} -> :read
      %{level: level} -> Apiary.Stages.run_access(level, dispatch_run, list)
    end
  end

  @doc false
  # work/1 is the work entry of `run` (a run, or a map with its `id`), as the run's run
  # configuration lists it: `%{name:, entry:, hosts:, row:}`, the entry a host credential
  # of the Forager contract (`name`, `purpose` `work`, `apply`, and `placeholders` where it
  # has some), the hosts of its apply items, each once, in their order, and the stored row
  # (`Apiary.Runs.RunCredential`), which the secrets request issues the entry's value
  # from (`Apiary.Runs.WorkCredential`). Nil for none. The entries of the collections of
  # its change requests are `others/1`'s.
  @spec work(map | nil) ::
          %{
            name: String.t(),
            entry: Jason.OrderedObject.t(),
            hosts: [String.t()],
            row: RunCredential.t()
          }
          | nil
  def work(run), do: listed(run, @work_name)

  @doc false
  # push/1 is the push entry of `run`, as `work/1` is the work entry, with `purpose`
  # `push` in its entry. Nil for a run with no push entry.
  @spec push(map | nil) ::
          %{
            name: String.t(),
            entry: Jason.OrderedObject.t(),
            hosts: [String.t()],
            row: RunCredential.t()
          }
          | nil
  def push(run), do: listed(run, @push_name)

  @doc false
  # others/1 is the entries of `run` for the collections of its change requests that are
  # not its target, as `work/1` is the work entry: the work entry and the push entry of
  # each collection, `work-2`, `push-2`, in the order of their numbers; `[]` for none.
  @spec others(map | nil) :: [
          %{
            name: String.t(),
            entry: Jason.OrderedObject.t(),
            hosts: [String.t()],
            row: RunCredential.t()
          }
        ]
  def others(%{id: run_id}) when is_binary(run_id) do
    from(c in RunCredential,
      where: c.run_id == ^run_id and c.purpose in [:work, :push],
      where: c.name not in [@work_name, @push_name],
      order_by: [asc: fragment("right(?, 1)", c.name), desc: c.name]
    )
    |> Repo.all()
    |> Enum.map(&listed_row/1)
  end

  def others(_run), do: []

  defp listed(%{id: run_id}, name) when is_binary(run_id) do
    query = from c in RunCredential, where: c.run_id == ^run_id and c.name == ^name

    case Repo.one(query) do
      nil ->
        nil

      %RunCredential{} = row ->
        listed_row(row)
    end
  end

  defp listed(_run, _name), do: nil

  defp listed_row(%RunCredential{} = row) do
    %{
      name: row.name,
      entry: listed_entry(row),
      hosts: ApplyTemplates.hosts(row.apply),
      row: row
    }
  end

  @doc false
  # harness/1 is the harness entries of `run`, as `work/1` is the work entry, with
  # `purpose` `harness`, in the order of their names; `[]` for none.
  @spec harness(map | nil) :: [
          %{
            name: String.t(),
            entry: Jason.OrderedObject.t(),
            hosts: [String.t()],
            row: RunCredential.t()
          }
        ]
  def harness(%{id: run_id}) when is_binary(run_id) do
    from(c in RunCredential,
      where: c.run_id == ^run_id and c.purpose == :harness,
      order_by: [asc: c.name]
    )
    |> Repo.all()
    |> Enum.map(&listed_row/1)
  end

  def harness(_run), do: []

  @doc false
  # workspace_hosts/1 is the hosts a run of `workspace` can gain with its work entry: the
  # hosts of the apply items (`Apiary.Integrations.ApplyTemplates.hosts/1`) of each adapter
  # whose collection is assigned to the workspace, is live and is on a connected
  # connection, and whose latest start said its collections have targets and declared apply
  # items (`form_work/4` takes such a collection). `[%{host:, adapter:}]`, the adapter as
  # `Apiary.Adapters.title/1` writes it, in the order of the collections' age. A run gains
  # only the hosts of the one collection it takes, an Explore run those of its
  # destinations (`form_destinations/1`). `[]` without the `factory` feature.
  @spec workspace_hosts(Apiary.Organisations.Workspace.t()) :: [
          %{host: String.t(), adapter: String.t()}
        ]
  def workspace_hosts(%Apiary.Organisations.Workspace{} = workspace) do
    if Apiary.Features.on?(:factory) do
      from([c, n, a] in with_adapter(),
        where: c.organisation_id == ^workspace.organisation_id,
        where: c.workspace_id == ^workspace.id,
        where: is_nil(c.ended_at) and n.state == :connected,
        where: a.targets == true and not is_nil(a.source_apply),
        order_by: [asc: c.inserted_at, asc: c.id]
      )
      |> Repo.all()
      |> Enum.flat_map(fn {_collection, _connection, adapter} ->
        for host <- ApplyTemplates.hosts(adapter.source_apply),
            do: %{host: host, adapter: Apiary.Adapters.title(adapter)}
      end)
      |> Enum.uniq()
    else
      []
    end
  end

  defp listed_entry(%{name: name, purpose: purpose, apply: apply, placeholders: placeholders}) do
    Jason.OrderedObject.new(
      [
        {"name", name},
        {"purpose", Atom.to_string(purpose)},
        {"apply", Enum.map(apply, &ApplyTemplates.ordered/1)}
      ] ++ if(placeholders, do: [{"placeholders", placeholders}], else: [])
    )
  end

  @doc false
  # insert!/2 stores `entry`, which `form_work/4` or `push_from/3` formed, for the registered
  # `run`, inside the claim's transaction.
  @spec insert!(RunCredential.t(), Run.t()) :: RunCredential.t()
  def insert!(%RunCredential{} = entry, %Run{id: run_id, registered_at: at}),
    do: Repo.insert!(%{entry | run_id: run_id, inserted_at: at})
end

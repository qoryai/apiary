defmodule Apiary.ChangeRequests.Page do
  @moduledoc false

  # The Change requests page of a workspace: the open change requests of the collections
  # that it has (`Apiary.ChangeRequests.open_in_workspace_query/1`), those that runs opened
  # and the seen ones, to a person who may read its work items (`work_item.read`).
  #
  # As on a work item's page (`Apiary.ChangeRequests.for_details/1`), a change request with
  # no `url` is not listed: its adapter reported no address, so it may not exist there.

  import Ecto.Query

  alias Apiary.{Access, Adapters, ChangeRequests, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Collection
  alias Apiary.Artifacts.Version
  alias Apiary.Dispatches.WritableChanges
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.PublicId
  alias Apiary.WorkItems.{Finished, WorkItem}

  @page_size 50
  @max_filter_values 100
  @states [:open, :handed_over, :conflicts, :checks_failing, :checks_running, :behind]

  # What a cursor's time may be: the years 0 to 9999.
  @cursor_microseconds -62_167_219_200_000_000..253_402_300_799_999_999

  # The fields of a change request that a row is made from.
  @fields [:id, :public_id, :organisation_id, :origin, :state, :handed_over_reported] ++
            [:adapter_id, :collection, :path, :external_ref, :url, :title, :change_kind] ++
            [:write_path, :author_name, :created_at, :opened_at]

  @no_page %{rows: [], next: nil, prev: nil, first: 0, total: 0}

  @typedoc "A state that the page filters by: a state of `Slots`, its checks, or behind."
  @type state ::
          :open | :handed_over | :conflicts | :checks_failing | :checks_running | :behind

  @typedoc "What a source calls one of a thing and many."
  @type noun :: %{one: String.t(), other: String.t()} | nil

  @typedoc """
  A row: `line`, as `t:Apiary.ChangeRequests.line/0` has it; the `noun` of the change
  request, as its integration has it; the `title` as the adapter reported it, nil where it
  reported none; `collection`, the collection's path, or its title; `work_items`, those of the workspace that it is linked
  to; `opened`, when it was opened and by whom: a run's row by nobody (nil), and nil for a
  seen row whose adapter did not report both; `unwritable`, whether it is a
  seen row with no `write_path`, or one that is its collection's default ref
  (`Apiary.Dispatches.WritableChanges.writes_default_ref?/1`); `taken_in`, whether a work
  item holds it as its source, as `get_take_in/2` says, so it has no Take in; and
  `comment`, for a seen row with no work item, the newest comment on it that is open.
  """
  @type row :: %{
          id: String.t(),
          origin: :run | :seen,
          line: ChangeRequests.line(),
          noun: noun,
          title: String.t() | nil,
          collection: String.t() | nil,
          work_items: [%{number: pos_integer, title: String.t()}],
          opened: %{by: String.t() | nil, at: DateTime.t()} | nil,
          unwritable: boolean,
          taken_in: boolean,
          comment: %{name: String.t(), text: String.t(), at: DateTime.t()} | nil
        }

  @typedoc """
  What the Take in page shows of a change request: its `row`, with `comment` whether or
  not it is linked; `body`, its text as the adapter reported it, and `body_format`, as
  `Apiary.ChangeRequests.ChangeRequest` has them; and `integration`, the name of its
  integration.
  """
  @type take_in :: %{
          row: row,
          body: String.t() | nil,
          body_format: String.t() | nil,
          integration: String.t()
        }

  @typedoc "A page: its rows, the cursors of the pages beside it, its first row's place, the count."
  @type page :: %{
          rows: [row],
          next: String.t() | nil,
          prev: String.t() | nil,
          first: non_neg_integer,
          total: non_neg_integer
        }

  @doc "states/0 is the states that the page filters by, in the order the menu has them."
  @spec states() :: [state]
  def states, do: @states

  @doc "page_size/0 is the most rows that a page has."
  @spec page_size() :: pos_integer
  def page_size, do: @page_size

  @doc """
  list_open/2 is a page of the open change requests of the scope's workspace, and an empty
  page to a person who may not read its work items. `params`, a map or a keyword list with
  atom keys or their strings:

    * `collection:` the id of a collection, the one that Qory Apiary gives it, or a list:
      the change requests of those collections;
    * `linked:` `yes`, those that a run opened, that are linked to a work item of the
      workspace or that one was taken in from, or `no`, the others;
    * `state:` one of `states/0`, or its string, or a list: those that have any of them;
    * `after:` or `before:` a cursor that a page gave, `next` or `prev`.

  A value that is not one of these, more than 100 values, a cursor not in the shape this
  function gives, and both cursors together match nothing. nil, `""` and `[]` are none.

  The one opened last is first: by `created_at`, when it was opened at the adapter's
  system, or by `opened_at` where the adapter did not report it, then by its public id.
  `first` is the place of the page's first row, from 1, and `total` counts the rows of
  every page.
  """
  @spec list_open(Scope.t(), map | keyword) :: page
  def list_open(%Scope{} = scope, params) when is_map(params) or is_list(params) do
    case workspace_id(scope) do
      {:ok, workspace_id} ->
        params = params(params)

        placed =
          workspace_id
          |> listed()
          |> collections(params.collection)
          |> linked(params.linked, workspace_id)
          |> states(params.state)
          |> placed()

        page = page(placed, params.after, params.before)
        %{page | rows: rows(page.rows, workspace_id)} |> Map.put(:total, count(placed))

      :error ->
        @no_page
    end
  end

  @doc """
  collections/1 is the collections of the scope's workspace, by title, each with its id, its
  title and how many open change requests the page lists of it.
  """
  @spec collections(Scope.t()) :: [%{key: String.t(), label: String.t(), count: non_neg_integer}]
  def collections(%Scope{} = scope) do
    case workspace_id(scope) do
      {:ok, workspace_id} ->
        counts =
          from(c in listed(workspace_id),
            group_by: [c.adapter_id, c.collection],
            select: {{c.adapter_id, c.collection}, count(c.id)}
          )
          |> Repo.all()
          |> Map.new()

        for %Collection{} = collection <- ChangeRequests.collections_of(workspace_id) do
          count = Map.get(counts, {collection.adapter_id, collection.external_ref}, 0)
          %{key: collection.id, label: title(collection), count: count}
        end
        |> Enum.sort_by(&{&1.label, &1.key})

      :error ->
        []
    end
  end

  @doc """
  get_seen/2 is the seen row that the page lists with the public id `id`, to a person who
  may read it, or nil.
  """
  @spec get_seen(Scope.t(), String.t()) :: ChangeRequest.t() | nil
  def get_seen(%Scope{} = scope, id) when is_binary(id) do
    case seen(scope, id) do
      {:ok, query, _workspace_id} -> Repo.one(query)
      :error -> nil
    end
  end

  @doc """
  get_take_in/2 is what the Take in page shows of the row that `get_seen/2` gives;
  `{:taken_in, number}`, the number of the work item of the workspace taken in from it,
  while that one is live and once its last stage is done; or nil where `get_seen/2` gives
  none, and for one taken in to another workspace. A work item that a member closed, or
  whose take in was undone, leaves its change request to be taken in again. A link takes
  nothing in.
  """
  @spec get_take_in(Scope.t(), String.t()) :: take_in | {:taken_in, pos_integer} | nil
  def get_take_in(%Scope{} = scope, id) when is_binary(id) do
    with {:ok, query, workspace_id} <- seen(scope, id),
         %ChangeRequest{} = row <- Repo.one(from c in query, select_merge: %{body: c.body}),
         :free <- taken(row, workspace_id),
         facts = facts([row], workspace_id),
         %Node{} = adapter <- facts.adapters[row.adapter_id] do
      %{
        row: row(row, Map.put(facts, :comments, comments([row.id]))),
        body: row.body,
        body_format: row.body_format,
        integration: Adapters.title(adapter)
      }
    else
      {:taken_in, _number} = taken -> taken
      _none -> nil
    end
  end

  # Whether a work item has the change request as its source, as `get_take_in/2` says.
  defp taken(%ChangeRequest{id: id}, workspace_id) do
    Repo.one(from w in WorkItem, where: w.source_change_request_id == ^id)
    |> Apiary.Stages.at_row()
    |> taken_of(workspace_id)
  end

  defp taken_of(work_item, workspace_id) do
    case work_item do
      nil ->
        :free

      %WorkItem{workspace_id: other} when other != workspace_id ->
        :elsewhere

      %WorkItem{state: :exploring, number: number} ->
        {:taken_in, number}

      %WorkItem{} = ended ->
        if Finished.finished?(ended), do: {:taken_in, ended.number}, else: :free
    end
  end

  defp seen(scope, id) do
    with {:ok, workspace_id} <- workspace_id(scope),
         true <- PublicId.valid?(ChangeRequest.prefix(), id) do
      query = from c in listed(workspace_id), where: c.public_id == ^id and c.origin == :seen
      {:ok, query, workspace_id}
    else
      _none -> :error
    end
  end

  defp workspace_id(
         %Scope{
           organisation: %Organisation{id: organisation_id},
           workspace: %Workspace{organisation_id: organisation_id} = workspace
         } = scope
       ) do
    if Access.can?(scope, :"work_item.read", workspace), do: {:ok, workspace.id}, else: :error
  end

  defp workspace_id(%Scope{}), do: :error

  ## The rows that the page has

  defp listed(workspace_id),
    do: from(c in ChangeRequests.open_in_workspace_query(workspace_id), where: not is_nil(c.url))

  defp collections(query, :none), do: query

  defp collections(query, values) do
    with {:ok, values} <- values,
         {:ok, ids} <- Ecto.Type.cast({:array, Ecto.UUID}, values) do
      where(
        query,
        exists(
          from k in Collection,
            where: k.id in ^ids,
            where: k.organisation_id == parent_as(:change_request).organisation_id,
            where: k.adapter_id == parent_as(:change_request).adapter_id,
            where: k.external_ref == parent_as(:change_request).collection,
            select: 1
        )
      )
    else
      _not -> where(query, false)
    end
  end

  defp linked(query, :none, _workspace_id), do: query

  defp linked(query, {:ok, ["yes"]}, workspace_id),
    do:
      where(
        query,
        [c],
        c.origin == :run or exists(link(workspace_id)) or exists(taken_in(workspace_id))
      )

  defp linked(query, {:ok, ["no"]}, workspace_id),
    do:
      where(
        query,
        [c],
        c.origin == :seen and not exists(link(workspace_id)) and
          not exists(taken_in(workspace_id))
      )

  defp linked(query, _other, _workspace_id), do: where(query, false)

  # A link that `Apiary.ChangeRequests.work_items_of/2` reads.
  defp link(workspace_id) do
    from l in Link,
      join: w in WorkItem,
      on: w.id == l.work_item_id,
      where: l.change_request_id == parent_as(:change_request).id,
      where: l.workspace_id == ^workspace_id and is_nil(l.removed_at),
      where: w.state != :undone,
      select: 1
  end

  # A work item taken in from the change request that `work_items_of/2` reads.
  defp taken_in(workspace_id) do
    from w in WorkItem,
      where: w.source_change_request_id == parent_as(:change_request).id,
      where: w.workspace_id == ^workspace_id and w.state != :undone,
      select: 1
  end

  defp states(query, :none), do: query

  defp states(query, values) do
    with {:ok, values} <- values,
         states = Enum.map(values, &state/1),
         true <- Enum.all?(states) do
      where(query, ^Enum.reduce(states, dynamic(false), &dynamic(^&2 or ^has(&1))))
    else
      _not -> where(query, false)
    end
  end

  defp state(value), do: Enum.find(@states, &(Atom.to_string(&1) == value))

  # What `Apiary.ChangeRequests.slots/1` gives an open row, as a condition.
  defp has(:conflicts), do: open_record("change.conflicted")
  defp has(:behind), do: open_record("change.out_of_date")
  defp has(:checks_failing), do: open_record("change.checks_failed")

  defp has(:checks_running),
    do: dynamic(^open_record("change.checks_running") and not (^has(:checks_failing)))

  defp has(:handed_over), do: dynamic(not (^has(:conflicts)) and ^handed_over())
  defp has(:open), do: dynamic(not (^has(:conflicts)) and not (^handed_over()))

  defp open_record(kind) do
    dynamic(
      exists(
        from f in Fact,
          where: f.change_request_id == parent_as(:change_request).id,
          where: f.kind == ^kind and f.state == :open,
          select: 1
      )
    )
  end

  defp handed_over do
    last_written =
      from v in Version,
        where: v.change_request_id == parent_as(:change_request).id,
        where: not is_nil(v.delivery_seq),
        order_by: [desc: v.number, desc: v.id],
        limit: 1,
        select: v.delivery_handed_over

    dynamic(
      [c],
      (c.origin == :seen and c.handed_over_reported) or
        (c.origin == :run and true in subquery(last_written))
    )
  end

  ## The order and the cursors

  # Each row's place in the order: its time and its public id.
  defp placed(query) do
    from c in query,
      select: %{
        id: c.id,
        public_id: c.public_id,
        at: type(coalesce(c.created_at, c.opened_at), :utc_datetime_usec)
      }
  end

  defp count(placed), do: Repo.aggregate(subquery(placed), :count)

  defp page(placed, nil, nil) do
    {rows, more} = placed |> fetch(:desc) |> Enum.split(@page_size)

    %{
      @no_page
      | rows: rows,
        next: if(more != [], do: cursor(List.last(rows))),
        first: if(rows == [], do: 0, else: 1)
    }
  end

  # The page behind the row that the cursor names; the first page when none is there.
  defp page(placed, cursor, nil) do
    with {:ok, position} <- position(cursor),
         {[first | _] = rows, more} <-
           placed |> beyond(:behind, position) |> fetch(:desc) |> Enum.split(@page_size) do
      ahead = ahead(placed, first)

      %{
        @no_page
        | rows: rows,
          next: if(more != [], do: cursor(List.last(rows))),
          prev: if(ahead > 0, do: cursor(first)),
          first: ahead + 1
      }
    else
      :error -> @no_page
      {[], []} -> page(placed, nil, nil)
    end
  end

  # The page ahead of the row that the cursor names, read backwards and turned round: the
  # first page when it would have the first row.
  defp page(placed, nil, cursor) do
    with {:ok, position} <- position(cursor),
         reversed = placed |> beyond(:ahead, position) |> fetch(:asc),
         {page, [_more | _]} <- Enum.split(reversed, @page_size) do
      rows = Enum.reverse(page)
      last = List.last(rows)

      %{
        @no_page
        | rows: rows,
          next: if(Repo.exists?(beyond(placed, :behind, last)), do: cursor(last)),
          prev: cursor(hd(rows)),
          first: ahead(placed, hd(rows)) + 1
      }
    else
      :error -> @no_page
      {_page, []} -> page(placed, nil, nil)
    end
  end

  defp page(_placed, _after, _before), do: @no_page

  defp fetch(placed, direction) do
    Repo.all(
      from p in subquery(placed),
        order_by: [{^direction, p.at}, {^direction, p.public_id}],
        limit: ^(@page_size + 1)
    )
  end

  defp ahead(placed, position), do: Repo.aggregate(beyond(placed, :ahead, position), :count)

  defp beyond(placed, :behind, %{at: at, public_id: id}),
    do:
      from(p in subquery(placed),
        where: fragment("(?, ?) < (?, ?)", p.at, p.public_id, ^at, ^id)
      )

  defp beyond(placed, :ahead, %{at: at, public_id: id}),
    do:
      from(p in subquery(placed),
        where: fragment("(?, ?) > (?, ?)", p.at, p.public_id, ^at, ^id)
      )

  defp cursor(%{at: at, public_id: id}), do: "#{DateTime.to_unix(at, :microsecond)}.#{id}"

  # Its size is bounded before it is split.
  defp position(cursor) when is_binary(cursor) and byte_size(cursor) <= 64 do
    with [microseconds, id] <- String.split(cursor, "."),
         true <- PublicId.valid?(ChangeRequest.prefix(), id),
         {microseconds, ""} when microseconds in @cursor_microseconds <-
           Integer.parse(microseconds) do
      {:ok, %{at: DateTime.from_unix!(microseconds, :microsecond), public_id: id}}
    else
      _not -> :error
    end
  end

  defp position(_cursor), do: :error

  ## What a row shows

  defp rows([], _workspace_id), do: []

  defp rows(placed, workspace_id) do
    ids = Enum.map(placed, & &1.id)
    rows = Repo.all(from c in ChangeRequest, where: c.id in ^ids, select: ^@fields)
    rows = Enum.sort_by(rows, fn row -> Enum.find_index(ids, &(&1 == row.id)) end)

    facts = facts(rows, workspace_id)
    unlinked = for row <- rows, row.origin == :seen, !facts.work_items[row.id], do: row.id
    facts = Map.put(facts, :comments, comments(unlinked))

    Enum.map(rows, &row(&1, facts))
  end

  # What the rows are made from, but their comments.
  defp facts(rows, workspace_id) do
    %{
      slots: ChangeRequests.slots(rows),
      work_items: ChangeRequests.work_items_of(Enum.map(rows, & &1.id), workspace_id),
      taken_in: taken_in(rows, workspace_id),
      adapters: adapters(rows),
      titles: titles(workspace_id)
    }
  end

  defp row(%ChangeRequest{} = row, facts) do
    adapter = facts.adapters[row.adapter_id]

    %{
      id: row.public_id,
      origin: row.origin,
      line:
        Map.merge(facts.slots[row.id], %{
          id: row.public_id,
          ref: row.external_ref,
          url: row.url
        }),
      noun: adapter && Adapters.change_noun(adapter, List.wrap(row.change_kind)),
      title: row.title,
      collection: row.path || facts.titles[{row.adapter_id, row.collection}],
      work_items:
        for(
          work_item <- Map.get(facts.work_items, row.id, []),
          do: Map.take(work_item, [:number, :title])
        ),
      opened: opened(row),
      unwritable: row.origin == :seen and unwritable?(row),
      taken_in: MapSet.member?(facts.taken_in, row.id),
      comment: facts.comments[row.id]
    }
  end

  # The ids of the seen rows that a work item holds as its source (`taken/2`).
  defp taken_in(rows, workspace_id) do
    ids = for row <- rows, row.origin == :seen, do: row.id

    from(w in WorkItem, where: w.source_change_request_id in ^ids)
    |> Repo.all()
    |> Apiary.Stages.at_row()
    |> Enum.reject(&(taken_of(&1, workspace_id) == :free))
    |> MapSet.new(& &1.source_change_request_id)
  end

  # A run of the work item taken in from it would push to its `write_path`, which may not
  # be its collection's default ref.
  defp unwritable?(%ChangeRequest{write_path: nil}), do: true
  defp unwritable?(row), do: WritableChanges.writes_default_ref?(row)

  defp opened(%ChangeRequest{origin: :run, opened_at: at}), do: %{by: nil, at: at}

  defp opened(%ChangeRequest{author_name: by, created_at: at})
       when is_binary(by) and not is_nil(at),
       do: %{by: by, at: at}

  defp opened(_row), do: nil

  defp comments([]), do: %{}

  defp comments(ids) do
    from(f in Fact,
      where: f.change_request_id in ^ids and f.state == :open,
      where: f.kind == "change.review_commented" and not is_nil(f.comment_text),
      distinct: f.change_request_id,
      order_by: [f.change_request_id, desc: f.reported_at, desc: f.id],
      select:
        {f.change_request_id,
         %{name: f.comment_author_name, text: f.comment_text, at: f.reported_at}}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp adapters(rows) do
    ids = rows |> Enum.map(& &1.adapter_id) |> Enum.uniq()
    Map.new(Repo.all(from n in Node, where: n.id in ^ids), &{&1.id, &1})
  end

  defp titles(workspace_id) do
    for collection <- ChangeRequests.collections_of(workspace_id),
        into: %{},
        do: {{collection.adapter_id, collection.external_ref}, title(collection)}
  end

  defp title(%Collection{title: title, target_path: path, external_ref: ref}),
    do: title || path || ref

  ## The params

  defp params(params) do
    params = Map.new(params)
    get = fn key -> Map.get(params, key, Map.get(params, Atom.to_string(key))) end

    %{
      collection: values(get.(:collection)),
      linked: values(get.(:linked)),
      state: values(get.(:state)),
      after: none_if_empty(get.(:after)),
      before: none_if_empty(get.(:before))
    }
  end

  # `:none`, `{:ok, strings}`, or `:error` for what matches nothing.
  defp values(none) when none in [nil, "", []], do: :none

  defp values(values) do
    values = List.wrap(values)

    if length(values) <= @max_filter_values and
         Enum.all?(values, &(is_binary(&1) or is_atom(&1))),
       do: {:ok, Enum.map(values, &to_string/1)},
       else: :error
  end

  defp none_if_empty(""), do: nil
  defp none_if_empty(value), do: value
end

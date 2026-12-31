defmodule Apiary.Facts do
  @moduledoc false

  # What adapters report with `POST /v1/work-item-events` (the integration contract's
  # `work-item-events.schema.json`, vendored under `priv/contract/integration/`): one
  # record for each subject, kind and key (`Apiary.Facts.Fact`).
  #
  # ## Reading the body: `read/1`
  #
  # The body is a decoded map that has no member twice at any depth
  # (`Apiary.Adapters.Wire.decode/1`). The schema checks it, and ignores a member that it
  # does not define. The schema's pattern of `must_understand` lists each member that the
  # schema defines, and Qory Apiary reads each of them, so a `must_understand` with any
  # other pointer is refused by the schema. No value that was sent goes into an error.
  #
  # The schema has `url`, the address of a change request, for the kind
  # `ticket.change_linked` alone: it refuses that kind without `url`, with a subject other
  # than `work_item_id`, or with a `key` that is not 64 lower-case hexadecimal characters,
  # and refuses `url` for every other kind. The event has `url`, nil for every other kind.
  # No check compares `key` with the SHA-256 of `url`. The record keeps `url`, as it keeps
  # the summary: set when the record is made, and replaced by an event that changes the
  # record.
  #
  # The schema has `failed_checks` for an `open` event of the kind `change.checks_failed`
  # alone. The event has it as sent, each check with its `name` and, where it has one, its
  # `log`, and nil for a body without it. No other member of a check is kept.
  #
  # The schema has `checks` for an `open` event of the kind `change.checks_passed` alone,
  # which it requires there. The event has each check with its `name` and `state`, and nil
  # for a body of every other kind.
  #
  # ## The answers: `report/2`
  #
  # In the contract's order: `{:error, :forbidden}` for a key that may not report
  # (`work_item_event.report`); for a `collection_ref`, the refusals of
  # `Apiary.Adapters.Collections.resolve/3`; `{:error, :invalid}` for a kind that no item
  # of the adapter's `event_kinds` has, and for `member.start`, a member's start
  # (`Apiary.Facts.MemberStart`); else `{:ok, :accepted}`, whether or not the event
  # changed anything.
  #
  # ## The subject
  #
  #   * `change_request_id` with `target`: the change request
  #     (`Apiary.ChangeRequests.ChangeRequest`) of the version with that public id that
  #     was sent to the key's adapter and `target.collection`, in any delivery state,
  #     where the change request is of that adapter and collection too. Any version of
  #     one change request is the same subject.
  #   * `change_ref`: the change request of the key's adapter with that `collection` and
  #     that `external_ref`, compared as given, one that a run opened or a seen one. One
  #     that a run opened is the subject while a live collection of its organisation and the
  #     adapter with that ref, or with that ref as its target, is assigned to a workspace.
  #     A seen one is the subject while a workspace has its collection
  #     (`Apiary.ChangeRequests.workspaces_of/1`).
  #   * `work_item_id`: the work item with that public id, taken in from the key's adapter
  #     and not undone. Another adapter's work item is no subject.
  #   * `collection_ref`: the adapter's live linked collection with that ref, while it has
  #     an open item.
  #
  # A `cleared` event is kept for a subject that has a record of its kind and key, whether
  # or not its collection is still linked or has an open item: the collection with that
  # ref that `Apiary.Adapters.Collections.lookup/2` finds, and a change request found by
  # its ref. The `409`s for an ended connection and an organisation out of use stay.
  #
  # A change request or a work item is a subject only while its organisation is connected
  # to the adapter and in use; with the connection ended, or the organisation out of use,
  # it is none, and no `409` says so. An event with no subject changes nothing.
  #
  # ## The record
  #
  # An `open` event with no record makes one. An event whose state is the record's, and
  # one whose `time` is not later than the record's, changes nothing, so a repeat and a
  # late event are dropped, with one exception: a later `open` event of an open
  # `change.checks_failed` or `change.checks_passed` record. The adapter sends it when the
  # list of checks changes for the same commit. It replaces the record's summary, checks
  # and time, and does nothing else: the record stays handled if it was, and no run starts.
  # A `cleared` event with no record changes nothing. Any other event sets the record's
  # state, summary, time, comment and checks, and an `open` one takes off the mark of a
  # member's Run another round on a comment (`Apiary.Facts.Comments`).
  #
  # The checks go once the record is cleared, by an event or with its change request. The
  # logs of failed ones are text from outside, so each statement that writes them is kept
  # out of the query log (`log: false`).
  #
  # A record of a seen change request has no work item and no workspace, so nothing that
  # reads the records of a work item finds it.
  #
  # ## What an event does to its change request
  #
  # Only an event that changed its record does any of this, in the record's transaction,
  # with the change request's work item held `FOR UPDATE`, or the seen change request
  # itself, the lock of `Apiary.ChangeRequests.finish/3` and `reopen/1`, after the work
  # item taken in from it, if any:
  #
  #   * `change.accepted`: the change request becomes `accepted`, unless it is already,
  #     and every other open record of it is cleared.
  #   * `change.closed`, `open`: an open change request becomes `closed`, and every other
  #     open record of it is cleared. `cleared`: a closed change request becomes `open`,
  #     once no `change.closed` record of it is open, whichever key each has. The records
  #     cleared at the close stay cleared.
  #   * `change.handed_over`: `handed_over_reported` becomes whether any
  #     `change.handed_over` record of the change request is open, so a late `cleared` of
  #     one key leaves it true while another key is open, and a close or an accept, which
  #     clears those records, makes it false. It writes no entry and leaves each version's
  #     `delivery_handed_over`.
  #
  # Every other kind is a record only.
  #
  # An event that changed the record of a change request then ends each run that a record
  # started which is open no more, cleared by the event or with its change request, where
  # the run still waits for a machine and nothing else open is left for it
  # (`Starter.cleared/1`).
  #
  # An `open` event that changed the record of a change request that a run opened then
  # starts a run of the work item, where a process that starts besides at take in takes it
  # and no run goes on (`Apiary.Facts.Starter`), after the change request's rows and what
  # `finish/3` writes. A `cleared` event that
  # changed a `change.base_failed` record of a collection then starts a run of each work
  # item with an open change request there, as an `open` event would
  # (`Starter.base_cleared/1`).
  #
  # An `open` `change.accepted` event that changed its record then passes the gate that
  # the work item waits at, the one whose run sent the change request or the one taken
  # in from it, where every change request that counts there is accepted
  # (`Apiary.Stages.pass_when_accepted/1`). It is the last write of the transaction.
  #
  # Once the transaction has committed, the queue of a workspace whose run ended is told
  # (`Apiary.Dispatches.broadcast/1`), and the workspace of a changed work item is told
  # `{:work_items_changed, [public id]}` (`Apiary.WorkItems.topic/1`). For an event that
  # changed the record of a change request, the work items are the one of the run that
  # opened it, if any, the one taken in from it, if any, and each one it has a link to that
  # no member removed, and the change
  # request's workspaces are told too (`Apiary.ChangeRequests.broadcast/1`). A `ticket.change_linked` event of a subject also
  # recomputes the links of the change requests with its `url`, whether or not it changed
  # its record (`Apiary.ChangeRequests.Matching.after_ticket_link/2`).

  import Ecto.Query, only: [from: 2]

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Collections, Connections, Wire}
  alias Apiary.Artifacts.Version
  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.{ChangeRequest, Matching}
  alias Apiary.Dispatches
  alias Apiary.Facts.{Fact, MemberStart, Starter}
  alias Apiary.Kinds.Schema
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.Sources.Item
  alias Apiary.WorkItems
  alias Apiary.WorkItems.WorkItem

  @action :"work_item_event.report"

  # The kinds whose later `open` event replaces the checks of an open record.
  @listing_checks ~w(change.checks_failed change.checks_passed)

  @typedoc "The subject of an event, as the body has it."
  @type subject ::
          {:change_request, version_public_id :: String.t(), collection :: String.t()}
          | {:change_ref, collection :: String.t(), ref :: String.t()}
          | {:work_item, public_id :: String.t()}
          | {:collection, ref :: String.t()}

  @typedoc "An adapter's event."
  @type event :: %{
          optional(:failed_checks) => [%{String.t() => String.t()}] | nil,
          optional(:checks) => [%{String.t() => String.t()}] | nil,
          time: DateTime.t(),
          kind: String.t(),
          key: String.t(),
          state: :open | :cleared,
          summary: String.t(),
          subject: subject,
          comment: %{author_name: String.t(), text: String.t(), url: String.t()} | nil,
          url: String.t() | nil
        }

  @doc """
  read/1 is `{:ok, event}` for a body as the contract has it, or `:error`.
  """
  @spec read(term) :: {:ok, event} | :error
  def read(%{} = body) do
    root = Schema.file!(["contract", "integration", "work-item-events.schema.json"])

    with {:ok, _body} <- JSV.validate(body, root, cast: false),
         {:ok, time} <- Wire.time(body["time"]) do
      {:ok,
       %{
         time: %{time | microsecond: {0, 6}},
         kind: body["kind"],
         key: body["key"],
         state: if(body["state"] == "open", do: :open, else: :cleared),
         summary: body["summary"],
         subject: subject(body),
         comment: comment(body["comment"]),
         url: body["url"],
         failed_checks: checks(body["failed_checks"], ["name", "log"]),
         checks: checks(body["checks"], ["name", "state"])
       }}
    else
      _ -> :error
    end
  end

  def read(_body), do: :error

  defp subject(%{"change_request_id" => id, "target" => %{"collection" => collection}}),
    do: {:change_request, id, collection}

  defp subject(%{"change_ref" => %{"collection" => collection, "ref" => ref}}),
    do: {:change_ref, collection, ref}

  defp subject(%{"work_item_id" => id}), do: {:work_item, id}
  defp subject(%{"collection_ref" => ref}), do: {:collection, ref}

  defp comment(%{"author_name" => name, "text" => text, "url" => url}),
    do: %{author_name: name, text: text, url: url}

  defp comment(nil), do: nil

  defp checks(nil, _members), do: nil
  defp checks(checks, members), do: Enum.map(checks, &Map.take(&1, members))

  @doc """
  report/2 keeps `event`, sent with the key of `key_scope`, as the module says:
  `{:ok, :accepted}`, or the refusal.
  """
  @spec report(Scope.t() | nil, event) ::
          {:ok, :accepted}
          | {:error, :forbidden | :ended | :suspended | :not_linked | :invalid}
  def report(key_scope, event) do
    with {:ok, adapter_id} <- Connections.key_rights(key_scope, @action),
         {:ok, collection} <- place(key_scope, adapter_id, event),
         :ok <- listed(key_scope, event.kind) do
      # A change request that went while its event was kept leaves nothing to change.
      case Repo.transact(fn -> keep(key_scope, adapter_id, collection, event) end) do
        {:ok, kept} -> told(event, kept)
        {:error, :not_found} -> :ok
      end

      {:ok, :accepted}
    end
  end

  # The collection of a `collection_ref`, by the rules of an adapter's items, or, for a
  # `cleared` event, the adapter's collection with that ref that has a record of the
  # event's kind and key, linked or not; nil for every other subject, which no
  # collection's refusal applies to.
  defp place(key_scope, adapter_id, %{subject: {:collection, ref}} = event) do
    case Collections.resolve(key_scope, ref, @action) do
      {:ok, collection, _scope} ->
        {:ok, collection}

      {:error, :not_linked} = refused ->
        case Collections.lookup(adapter_id, ref) do
          %Collection{adapter_id: ^adapter_id} = collection ->
            if kept?(%{collection_id: collection.id}, event),
              do: {:ok, collection},
              else: refused

          _none ->
            refused
        end

      refused ->
        refused
    end
  end

  defp place(_key_scope, _adapter_id, _event), do: {:ok, nil}

  # Whether `event` is `cleared` and its subject `of` has a record of its kind and key:
  # such an event is kept wherever the subject's place stands.
  defp kept?(of, %{state: :cleared} = event), do: Repo.exists?(record(of, event))
  defp kept?(_of, _event), do: false

  # Kinds are compared as strings, as the contract has it. A start is no adapter's kind
  # (`Apiary.Facts.MemberStart`).
  defp listed(%Scope{access_key: %{node: %Node{event_kinds: kinds}}}, kind) do
    if kind not in MemberStart.kinds() and Enum.any?(kinds, &(&1["kind"] == kind)),
      do: :ok,
      else: {:error, :invalid}
  end

  # `{:ok, {:changed, of, work_item, queues}}` once the record says the event, `{:ok,
  # {:unchanged, of, work_item, []}}` where it changes nothing, and `{:ok, nil}` for no
  # subject. `of` and `work_item` are as `held/3` answers them, and `queues` the ids of the
  # workspaces whose runs the event ended, with what the gates it passed tell
  # (`Apiary.Stages.pass_when_accepted/1`).
  # `{:error, :not_found}`, which rolls the record back, once the change request is gone.
  defp keep(key_scope, adapter_id, collection, %{subject: subject} = event) do
    with {of, work_item} <- held(adapter_id, collection, subject, event),
         true <- connected?(key_scope, adapter_id, of) do
      stored = store(of, adapter_id, event)

      with :ok <- if(stored == :changed, do: effect(of, event), else: :ok) do
        queues = if stored == :changed, do: cleared(of), else: []
        if stored == :changed, do: start(of, event)
        passed = if stored == :changed, do: accepted(of, event), else: []
        {:ok, {stored, of, work_item, queues ++ passed}}
      end
    else
      _no_subject -> {:ok, nil}
    end
  end

  defp cleared(%{change_request: %ChangeRequest{} = row}), do: Starter.cleared(row)
  defp cleared(_of), do: []

  defp start(%{change_request: %ChangeRequest{} = row}, %{state: :open} = event),
    do: Starter.opened(row.work_item_id, row.id, {event.kind, event.key})

  defp start(%{collection_id: id}, %{kind: "change.base_failed", state: :cleared}),
    do: Starter.base_cleared(id)

  defp start(_of, _event), do: :ok

  # The gates that an accepted change request passes, of the work item that `held/3`
  # holds.
  defp accepted(
         %{change_request: %ChangeRequest{} = row},
         %{kind: "change.accepted", state: :open}
       ) do
    case row.work_item_id || taken_in_from(row.id) do
      nil -> []
      id -> Apiary.Stages.pass_when_accepted(id)
    end
  end

  defp accepted(_of, _event), do: []

  defp taken_in_from(id),
    do: Repo.one(from w in WorkItem, where: w.source_change_request_id == ^id, select: w.id)

  # The subject, held: `{of, work_item}`, where `of` is the subject's columns of a record,
  # with the change request as read under its work item's lock, or under the lock of the
  # seen row, and `work_item` the subject's, `{workspace_id, public_id}`, or nil for a
  # seen change request and a collection; nil for no subject.
  defp held(adapter_id, _collection, {:change_request, public_id, collection}, _event) do
    Repo.one(
      from v in Version,
        where: v.public_id == ^public_id and v.delivery_adapter_id == ^adapter_id,
        where: v.delivery_collection_ref == ^collection,
        select: v.change_request_id
    )
    |> held_change_request(adapter_id, collection)
  end

  defp held(adapter_id, _collection, {:change_ref, collection, ref}, event) do
    row = by_ref(adapter_id, collection, ref)

    if row && (place_held?(row) or kept?(%{change_request_id: row.id}, event)) do
      held_change_request(row.id, adapter_id, collection) ||
        held_again(row, adapter_id, collection, ref)
    end
  end

  defp held(adapter_id, _collection, {:work_item, public_id}, _event) do
    work_item =
      Repo.one(
        from w in WorkItem,
          where: w.public_id == ^public_id and w.adapter_id == ^adapter_id,
          where: w.state != :undone,
          lock: "FOR UPDATE"
      )

    if work_item do
      {%{
         organisation_id: work_item.organisation_id,
         workspace_id: work_item.workspace_id,
         work_item_id: work_item.id
       }, {work_item.workspace_id, work_item.public_id}}
    end
  end

  defp held(_adapter_id, %Collection{} = collection, {:collection, _ref}, event) do
    of = %{
      organisation_id: collection.organisation_id,
      workspace_id: collection.workspace_id,
      collection_id: collection.id
    }

    open? =
      Repo.exists?(from i in Item, where: i.collection_id == ^collection.id and i.state == :open)

    if open? or kept?(of, event), do: {of, nil}
  end

  # The change request `id`, where it is one of the adapter at `collection`: a version
  # sent to the adapter may belong to a change request of another adapter, which is no
  # subject of this adapter's event.
  defp held_change_request(nil, _adapter_id, _collection), do: nil

  defp held_change_request(id, adapter_id, collection) do
    work_item =
      Repo.one(
        from w in WorkItem,
          join: c in ChangeRequest,
          on: c.work_item_id == w.id,
          where: c.id == ^id and c.adapter_id == ^adapter_id and c.collection == ^collection,
          lock: fragment("FOR UPDATE OF ?", w),
          select: {w.workspace_id, w.public_id}
      )

    # Read after the lock, so the state is the one that the last holder wrote.
    with true <- work_item != nil or held_seen?(id, adapter_id, collection),
         %ChangeRequest{} = row <- Repo.get(ChangeRequest, id) do
      {%{
         organisation_id: row.organisation_id,
         workspace_id: row.workspace_id,
         work_item_id: row.work_item_id,
         change_request_id: row.id,
         change_request: row
       }, work_item}
    else
      _no_subject -> nil
    end
  end

  defp by_ref(adapter_id, collection, ref) do
    Repo.one(
      from c in ChangeRequest,
        where: c.adapter_id == ^adapter_id and c.collection == ^collection,
        where: c.external_ref == ^ref
    )
  end

  # A seen change request may be folded into the one of a run while its row is waited for
  # (`Apiary.ChangeRequests.addressed/2`): the run's has the ref now, and is the subject.
  defp held_again(%ChangeRequest{id: id, origin: :seen}, adapter_id, collection, ref) do
    case by_ref(adapter_id, collection, ref) do
      %ChangeRequest{id: now_id} = row when now_id != id ->
        if place_held?(row), do: held_change_request(now_id, adapter_id, collection)

      _none_or_the_same ->
        nil
    end
  end

  defp held_again(%ChangeRequest{}, _adapter_id, _collection, _ref), do: nil

  # Whether `id` is a seen change request of the adapter at `collection`, which has no
  # work item; it is then held `FOR UPDATE`, after the work item taken in from it.
  defp held_seen?(id, adapter_id, collection) do
    _taken_in =
      Repo.one(
        from w in WorkItem,
          where: w.source_change_request_id == ^id,
          lock: "FOR UPDATE",
          select: w.id
      )

    Repo.one(
      from c in ChangeRequest,
        where: c.id == ^id and c.adapter_id == ^adapter_id and c.collection == ^collection,
        where: c.origin == :seen,
        lock: "FOR UPDATE",
        select: c.id
    ) != nil
  end

  # Whether the organisation of a change request or of a work item is connected to the
  # adapter and in use, as `Apiary.Adapters.Collections.resolve/3` asks for a collection,
  # which has asked it already. A subject of an organisation whose connection ended, or
  # that is out of use, is no subject.
  defp connected?(_key_scope, _adapter_id, %{collection_id: _id}), do: true

  defp connected?(key_scope, adapter_id, %{organisation_id: organisation_id}) do
    connection = Connections.connected(adapter_id, organisation_id)

    connection != nil and
      match?({:ok, _scope}, Connections.in_use(key_scope, connection, @action))
  end

  # Whether the collection of a change request found by its ref makes it a subject.
  defp place_held?(%ChangeRequest{origin: :seen} = row),
    do: ChangeRequests.workspaces_of(row) != []

  defp place_held?(%ChangeRequest{} = row), do: linked?(row)

  # Whether a live collection of the change request's organisation and adapter, with the
  # ref that the change request's collection has or with it as its target, is assigned to
  # a workspace.
  defp linked?(%ChangeRequest{adapter_id: adapter_id, collection: collection} = row) do
    Repo.exists?(
      from c in Collection,
        where: c.organisation_id == ^row.organisation_id,
        where: c.adapter_id == ^adapter_id and is_nil(c.ended_at),
        where: not is_nil(c.workspace_id),
        where: c.external_ref == ^collection or c.target_collection_external_ref == ^collection
    )
  end

  # `:changed` once the record of `of`, the event's kind and its key says the event;
  # `:unchanged` for a repeat, a late event, and a `cleared` with no record, and for a
  # later event that lists checks, which replaces what the open record says and starts no run.
  defp store(of, adapter_id, event) do
    case {Repo.one(from f in record(of, event), lock: "FOR UPDATE"), event.state} do
      {nil, :cleared} ->
        :unchanged

      {nil, :open} ->
        insert(of, adapter_id, event)

      {%Fact{state: :open} = fact, :open} when event.kind in @listing_checks ->
        say_again(fact, event)

      {%Fact{state: state}, state} ->
        :unchanged

      {%Fact{} = fact, _state} ->
        if DateTime.compare(event.time, fact.reported_at) == :gt do
          # A record that opens again is not handled, whoever handled it before, and a
          # comment that opens again waits for a member's act again (`Apiary.Facts.Comments`).
          unmarked =
            if event.state == :open,
              do: [
                acted_by_id: nil,
                acted_at: nil,
                acted_dispatch_run_id: nil,
                acted_work_item_id: nil
              ],
              else: []

          {1, _rows} =
            Repo.update_all(
              from(f in Fact, where: f.id == ^fact.id),
              [
                set:
                  [
                    {:handled_at, nil},
                    {:handled_by, %{}},
                    {:updated_at, DateTime.utc_now()} | unmarked
                  ] ++ said(event)
              ],
              log: false
            )

          :changed
        else
          :unchanged
        end
    end
  end

  # `updated_at` stays: it is when the record opened, which a start compares with the runs
  # before it (`Apiary.Facts.Starter`).
  defp say_again(fact, event) do
    if DateTime.compare(event.time, fact.reported_at) == :gt do
      Repo.update_all(
        from(f in Fact, where: f.id == ^fact.id),
        [set: Keyword.take(said(event), [:summary, :failed_checks, :checks, :reported_at])],
        log: false
      )
    end

    :unchanged
  end

  # Another request may have made the record since the read: the insert then waits for it
  # and adds nothing, and the event is judged against that record.
  defp insert(of, adapter_id, event) do
    now = DateTime.utc_now()

    fields =
      of
      |> Map.delete(:change_request)
      |> Map.merge(%{
        id: Ecto.UUID.generate(),
        adapter_id: adapter_id,
        kind: event.kind,
        key: event.key,
        inserted_at: now,
        updated_at: now
      })
      |> Map.merge(Map.new(said(event)))

    case Repo.insert_all(Fact, [fields], on_conflict: :nothing, log: false) do
      {1, _rows} -> :changed
      {0, _rows} -> store(of, adapter_id, event)
    end
  end

  defp said(%{comment: comment} = event) do
    [
      state: event.state,
      summary: event.summary,
      reported_at: event.time,
      comment_author_name: comment && comment.author_name,
      comment_text: comment && comment.text,
      comment_url: comment && comment.url,
      url: event.url,
      failed_checks: event[:failed_checks],
      checks: event[:checks]
    ]
  end

  defp record(%{change_request_id: id}, event),
    do: from(f in keyed(event), where: f.change_request_id == ^id)

  defp record(%{work_item_id: id}, event),
    do: from(f in keyed(event), where: f.work_item_id == ^id and is_nil(f.change_request_id))

  defp record(%{collection_id: id}, event),
    do: from(f in keyed(event), where: f.collection_id == ^id)

  defp keyed(event), do: from(f in Fact, where: f.kind == ^event.kind and f.key == ^event.key)

  # What the stored event does to its change request: `:ok`, or `{:error, :not_found}`
  # once the change request is gone.
  defp effect(%{change_request: %ChangeRequest{} = row}, event),
    do: effect(row, event.kind, event.state, event)

  defp effect(_of, _event), do: :ok

  defp effect(%ChangeRequest{state: :accepted}, "change.accepted", :open, _event), do: :ok

  defp effect(row, "change.accepted", :open, event), do: finish(row, :accepted, event)

  defp effect(%ChangeRequest{state: :open} = row, "change.closed", :open, event),
    do: finish(row, :closed, event)

  # Opened again only once no close of it is open: another key's close may still apply.
  defp effect(%ChangeRequest{state: :closed} = row, "change.closed", :cleared, _event) do
    if open?(row.id, "change.closed"),
      do: :ok,
      else: with({:ok, _row} <- ChangeRequests.reopen(row), do: :ok)
  end

  defp effect(%ChangeRequest{id: id}, "change.handed_over", _state, _event),
    do: reported_handed_over(id)

  defp effect(_row, _kind, _state, _event), do: :ok

  # Whether a record of the kind is open for the change request.
  defp open?(id, kind) do
    Repo.exists?(
      from f in Fact, where: f.change_request_id == ^id and f.kind == ^kind and f.state == :open
    )
  end

  @doc """
  reported_handed_over/1 sets `handed_over_reported` of the change request `id` to whether
  any `change.handed_over` record of it is open, whichever key the record has.
  """
  @spec reported_handed_over(Ecto.UUID.t()) :: :ok
  def reported_handed_over(id) do
    Repo.update_all(from(c in ChangeRequest, where: c.id == ^id),
      set: [handed_over_reported: open?(id, "change.handed_over")]
    )

    :ok
  end

  # The change request ends, and every open record of it but the event's is cleared.
  defp finish(%ChangeRequest{id: id} = row, state, event) do
    with {:ok, _row} <- ChangeRequests.finish(row, state, event.time) do
      Repo.update_all(
        from(f in Fact,
          where: f.change_request_id == ^id and f.state == :open,
          where: not (f.kind == ^event.kind and f.key == ^event.key)
        ),
        set: [
          state: :cleared,
          failed_checks: nil,
          checks: nil,
          updated_at: DateTime.utc_now()
        ]
      )

      reported_handed_over(id)
    end
  end

  # Once the event is answered: the queues and the workspaces of what it changed are told,
  # and a ticket's link to a change request is matched. The link is matched for an event that
  # changed nothing too: it may be sent again because the first match failed.
  defp told(event, {stored, of, work_item, queues}) do
    Dispatches.broadcast(queues)
    if stored == :changed, do: broadcast(of, work_item)

    with %{kind: "ticket.change_linked"} <- event,
         {_workspace_id, public_id} <- work_item,
         do: Matching.after_ticket_link(public_id, event.url)

    :ok
  end

  defp told(_event, nil), do: :ok

  # A message that cannot be sent is dropped, and the event is answered as it went.
  defp broadcast(%{change_request: %ChangeRequest{} = row}, _work_item),
    do: ChangeRequests.broadcast(row)

  defp broadcast(_of, {workspace_id, public_id}) do
    _sent =
      Phoenix.PubSub.broadcast(
        Apiary.PubSub,
        WorkItems.topic(workspace_id),
        {:work_items_changed, [public_id]}
      )

    :ok
  end

  # The base of the collection changed, which may hold a queued run of each work item with an
  # open change request there, or let it go (`Apiary.Facts.Base`).
  defp broadcast(%{collection_id: id}, nil) do
    for(w <- Starter.on_base(id), do: {:work_item, w.workspace_id, w.public_id})
    |> Dispatches.broadcast()
  end

  defp broadcast(_of, nil), do: :ok
end

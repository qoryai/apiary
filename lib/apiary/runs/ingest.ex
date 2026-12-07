defmodule Apiary.Runs.Ingest do
  @moduledoc """
  Stores a verified delivery: the receiving side of the record.

  `ingest/3` takes the access key the request was verified under, the parsed
  batch and what the request's headers said, and in one transaction creates the
  run in the key's workspace when its subject is new, inserts the events that are
  new, records the delivery and counts. It projects nothing: once the
  transaction has committed, the use of the key is recorded, the projector is
  asked to project the run, without waiting for it, and the caller answers.

  Delivery is at least once and in any order, so nothing here is an error that
  the gateway could cause by sending again: an event already stored is skipped, a
  delivery already recorded is answered as before, and an event that collides
  with another (its id under a different run, or its sequence under a different
  id) is dropped and counted.

  **Where a run runs.** A run starts by its registration (`Apiary.Runs.Registration`),
  which the node's instance limit admits (`Apiary.Nodes.admit/4`) and which creates its
  row: its batches are stored on that row and admitted by nothing again. A batch of a run
  the workspace does not hold creates it, on the node of the key it came with and the
  instance id it claimed (`Apiary.Nodes.placement/2`), both fixed from then on, and held
  to no limit; each delivery records its instance id too. A batch whose subject is a run
  id the instance gave a run itself opens no run: from a key that does not reach a run
  under that id, such as a key of another workspace, or a gateway that may not serve the
  run's, it is refused whole, `{:error, :run_id_used}`, and nothing of it is stored.

  **Who may send.** A run's batches, its heartbeats among them, are taken only from the
  active keys of the node or node pool it is bound to (`Apiary.Runs.Sender`): the node
  whose key registered it, or whose key's batch opened it. A batch of a run of another
  node is refused whole, `{:error, :wrong_node}`, and nothing of it is stored: a batch is
  one run's, every event's subject the same. A run through a gateway takes them from the
  gateway that attached it, under any of its active keys, and from the instance that
  attached it alone (`meta.instance_id`): a batch from another node's key, or from
  another instance of the gateway, is refused whole, `{:error, :wrong_gateway}`, until the
  run's sending has ended (`Apiary.Runs.Sender.sending_ended?/1`: its exit arrived, it was
  lost after its attach, or its events were pruned). From then on a batch from any
  instance of the gateway is answered as the attaching instance's would be: a resend is
  deduplicated, and a run whose events were pruned is answered 410. Each event is stored
  with the instance id of the request that delivered it (`events.node_instance_id`), and
  after a loss, only the attaching instance's heartbeat makes the run live again, once that
  instance is known (`Apiary.Runs.Fold`). A run attached before
  its instance was known takes the instance of the first batch its gateway sends while
  its sending has not ended, under the run's row lock.

  **The end.** Once a member cancelled the run (`Apiary.Runs.cancel/2`), or its starter gave
  its outcome (`Apiary.Runs.Outcome`), the result of each batch of the run has `end`:
  `cancelled` with the reason `cancelled_by_member` for the cancel, which comes first,
  else the outcome's state and reason. The result has no `end` once the run's
  `dev.qory.run.exited` arrives: not for the batch with the exit, nor for any after it.

  Nothing of the request's headers but the versions, the instance id and the run
  configuration digest is stored, and nothing of an event is logged: the insert of the
  events is kept out of the query log.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Apiary.{Access, AccessKeys, Nodes, PublicId}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Organisations.Workspace
  alias Apiary.Policy.Serving
  alias Apiary.Repo
  alias Apiary.Runs.{Batch, Delivery, Event, Number, Projector, Run, Sender}

  @digest ~r/\Asha256=[0-9a-f]{64}\z/
  @log "dev.qory.run.log"
  @exited "dev.qory.run.exited"
  # The event at whose storing the receiver ends a run's build, while the run has no
  # stored report of its image, `dev.qory.run.built`, which ends it when its record is
  # written (`Apiary.Dispatches.Built`).
  @session_started "dev.qory.session.started"
  @insert_chunk 500

  @typedoc """
  What the request said beside its body: `contract_version`, the revision of
  `X-Qory-Contract-Version`, which the gateway sends on every request and the events
  endpoint has checked; `delivery_id` (`X-Qory-Delivery`; read as none when it is
  not a UUID in its text form), `forager_version`, `run_configuration`
  (`X-Qory-Run-Configuration`) and `instance_id` (`X-Qory-Instance-Id`, as the request
  verified it), each nil when not sent.
  """
  @type meta :: %{
          required(:contract_version) => pos_integer,
          optional(:delivery_id) => String.t() | nil,
          optional(:instance_id) => String.t() | nil,
          optional(:forager_version) => String.t() | nil,
          optional(:run_configuration) => String.t() | nil
        }

  @doc """
  Stores the batch. `{:ok, result}` with `status` 202, or 410 when retention has pruned
  the run's events (`runs.events_pruned_at`) and nothing but the delivery was recorded;
  `inserted` events were new, `duplicates` were already held, `conflicts` were dropped,
  and `repeated` says the delivery id had been recorded before; `managed` says whether
  the workspace serves a run configuration (nil when that could not be read) and
  `run_configuration_digest` is the digest in force for the run's target, for the
  answer's headers (nil for a workspace that is not managed, and when it could not be
  read); `end` is the run's outcome, `%{state: state, reason: reason}` (reason nil when it
  gave none), while the run has one and no `dev.qory.run.exited` has arrived, else nil.
  `{:error, :unavailable}` when the batch could not be stored, `{:error, :not_found}` when
  the key may not post (`run.post_events` in `Apiary.Access`), `{:error, :run_id_used}`
  when the batch's subject is a run id the instance gave a run itself, which no batch
  opens, and the key reaches no run under it, `{:error, :wrong_node}` when the run is
  another node's, and `{:error, :wrong_gateway}` when the run goes through a gateway and
  the batch is not from the gateway that attached it and its attaching instance
  (`Apiary.Runs.Sender`), with nothing stored. Then, for a run through
  a gateway that may no longer serve the run's workspace (`Apiary.Runs.Sender.serves?/2`,
  asked under the run's lock), `{:error, :workspace_not_served}`, with nothing stored and
  nothing of the run told: before the pruned run's answer and before a delivery id
  recorded before is answered again.

  The digest the request reported (`meta.run_configuration`) is kept on the delivery
  and, as the last one reported, on the run. The digest in force is read after the
  commit, outside the run's lock, and never rendered: a read that says the workspace is
  managed, then one read of an index for the digest, two when the run's target has
  no separate configuration and the baseline's is read after it.
  """
  @spec ingest(AccessKey.t(), Batch.t(), meta) ::
          {:ok, map}
          | {:error,
             :unavailable
             | :not_found
             | :run_id_used
             | :wrong_node
             | :wrong_gateway
             | :unauthorized
             | :workspace_not_served}
  def ingest(%AccessKey{} = access_key, %Batch{} = batch, %{contract_version: _} = meta) do
    now = DateTime.utc_now()
    delivery_id = delivery_id(meta)
    # A verified key carries its workspace and node; one that does not is given them here.
    access_key = Repo.preload(access_key, [:workspace, :node])

    scope =
      access_key
      |> Scope.for_access_key()
      |> Scope.for_run(Sender.recorded(access_key, batch.subject))

    with :ok <- may_post(scope),
         {:ok, result} <- transact(access_key, batch, meta, delivery_id, now) do
      if not result.repeated, do: touch(access_key, meta, now)
      if result.conflicts > 0, do: log_conflicts(result)
      if result.status == 202, do: Projector.project_async(result.run)

      {:ok, Map.merge(result, in_force(place(result.run, access_key), result.run, batch, meta))}
    end
  end

  # What is read for the run is read under its own place, a gateway's batch's too.
  defp place(%Run{} = run, access_key), do: Sender.place_key(run, access_key)
  defp place(nil, access_key), do: access_key

  # A key's scope is never refused a role here; what can refuse it is a feature the instance
  # does not have.
  defp may_post(scope) do
    case Access.authorize(scope, :"run.post_events", Scope.key_place(scope)) do
      :ok -> :ok
      {:error, _reason} -> {:error, :not_found}
    end
  end

  # What the answer's digests are decided by, read after the commit and never failing the
  # delivery: whether the workspace's policy is managed (nil when that could not be read),
  # and, for a managed workspace, the digest of the run configuration in force for the
  # run.
  defp in_force(access_key, run, batch, meta) do
    if Serving.managed?(access_key) do
      digest = Serving.digest_for(access_key, run, batch, run_configuration(meta))
      %{managed: true, run_configuration_digest: digest}
    else
      %{managed: false, run_configuration_digest: nil}
    end
  rescue
    _exception -> %{managed: nil, run_configuration_digest: nil}
  end

  # Whatever the database refuses or cannot do is `{:error, :unavailable}`, a
  # 503 the gateway retries, never an exception into the request. The log line
  # names the exception's module and nothing else: a Postgres message can
  # quote the row, which is an event.
  defp transact(access_key, batch, meta, delivery_id, now) do
    Repo.transact(fn -> store(access_key, batch, meta, delivery_id, now) end)
  rescue
    exception ->
      Logger.error("a delivery could not be stored: #{inspect(exception.__struct__)}")
      {:error, :unavailable}
  end

  defp store(access_key, batch, meta, delivery_id, now) do
    building = lock_building(batch)

    case held(access_key, batch, meta, now) do
      # A gateway's batch of a run that is not one it attached: a gateway opens no run.
      nil ->
        {:error, :wrong_gateway}

      {:error, :run_id_used} = refused ->
        refused

      run ->
        with {:ok, run} <- sender(run, access_key, meta),
             do: stored(run, access_key, batch, meta, delivery_id, building, now)
    end
  end

  # The id of the run of the queue under the batch's run id that builds and whose build
  # is not over (`Apiary.Dispatches.DispatchRun`, `build_over_at`), locked
  # `FOR NO KEY UPDATE`, for a batch with a session's start; nil otherwise. It is
  # locked before the run's row, as every path that locks both takes them
  # (`Apiary.Dispatches.Slots`), and `FOR NO KEY UPDATE`, which the `FOR KEY SHARE` of a
  # projection's foreign key check never waits on. Two batches with such events take
  # turns here, and the second finds the build over and locks nothing, unless the first
  # left it live for a stored report.
  defp lock_building(%Batch{subject: subject, events: events}) do
    if Batch.uuid?(subject) and Enum.any?(events, &(&1.type == @session_started)) do
      Repo.one(
        from d in DispatchRun,
          where: d.run_id == ^subject and d.step != ^DispatchRun.prebuild(),
          where: not is_nil(d.environment_ref) and is_nil(d.build_over_at),
          select: d.id,
          lock: "FOR NO KEY UPDATE"
      )
    end
  end

  # Another node's run, or another instance's of the gateway that attached it while the
  # run's sending has not ended: refused whole, before anything of the batch is recorded,
  # and the transaction rolls back. A run through a gateway whose attaching instance is
  # not known yet takes this one's (`Apiary.Runs.Sender.batch_sender/3`).
  defp sender(run, access_key, meta) do
    case Sender.batch_sender(run, access_key, meta[:instance_id]) do
      {:ok, run} -> {:ok, run}
      :refused -> {:error, Sender.refusal(run)}
    end
  end

  defp stored(run, access_key, batch, meta, delivery_id, building, now) do
    # The delivery's row, by Qory's id: a batch that named no delivery id has none to
    # find it by.
    row_id = Ecto.UUID.generate()

    cond do
      # A run through a gateway is held to its own place, as a key of it would be.
      (refused = place_refusal(run, access_key)) != :ok ->
        refused

      # The gateway may no longer serve the run's workspace, decided as at the attach:
      # refused whole, before the delivery id is read or recorded, so it is told nothing of
      # the run, not even of a delivery accepted before (fails closed).
      not Sender.serves?(run, access_key) ->
        {:error, :workspace_not_served}

      # Retention deleted the run's events, and with them what a replay would be
      # deduplicated against: the workspace wants nothing more of this run.
      not is_nil(run.events_pruned_at) ->
        {:ok, gone(access_key, run, batch, meta, delivery_id, now)}

      not new_delivery?(row_id, access_key, run, batch, meta, delivery_id, now) ->
        {:ok, %{result(202, run) | repeated: true, end: run_end(run, batch)}}

      true ->
        {stored_batch, pruned} = without_pruned_log(run, batch)
        instance_id = placement(access_key, meta).node_instance_id

        {inserted, duplicates, conflicts, types} =
          insert_events(run, stored_batch, instance_id, now)

        build_over(run, building, types, now)
        record_delivery(row_id, inserted)
        run = count(run, inserted, run_configuration(meta), now)

        {:ok,
         %{
           result(202, run)
           | inserted: inserted,
             duplicates: duplicates + pruned,
             conflicts: conflicts,
             end: run_end(run, batch)
         }}
    end
  end

  # A member's cancel (`Apiary.Runs.Cancel`), `cancelled` with its reason, else the run's
  # outcome, while the run has one of the two and its exit has not arrived: not in this
  # batch, and not among the stored events. Read under the run's lock, so the next batch
  # reads a cancel or an outcome stored meanwhile.
  defp run_end(%Run{outcome_state: nil, cancel_requested_at: nil}, _batch), do: nil

  defp run_end(%Run{} = run, %Batch{events: events}) do
    exited? =
      Enum.any?(events, &(&1.type == @exited)) or
        Repo.exists?(from e in Event, where: e.run_id == ^run.id and e.type == @exited)

    cond do
      exited? -> nil
      Run.cancel_requested?(run) -> %{state: "cancelled", reason: Run.cancel_reason()}
      true -> %{state: run.outcome_state, reason: run.outcome_reason}
    end
  end

  # A run whose log retention has pruned takes no more log events: the ones it had are
  # gone, so a replay of them could not be told from new ones, and any that is new is
  # older than the workspace keeps log output. They are answered as duplicates; every
  # other event is still deduplicated against the events the run keeps.
  defp without_pruned_log(%Run{log_pruned_at: nil}, batch), do: {batch, 0}

  defp without_pruned_log(%Run{}, %Batch{events: events} = batch) do
    kept = Enum.reject(events, &(&1.type == @log))
    {%{batch | events: kept}, length(events) - length(kept)}
  end

  # Retention has pruned the run's events: the delivery is recorded, nothing else is
  # kept.
  defp gone(access_key, run, batch, meta, delivery_id, now) do
    repeated =
      not new_delivery?(Ecto.UUID.generate(), access_key, run, batch, meta, delivery_id, now, 410)

    %{result(410, nil) | repeated: repeated}
  end

  # The run of the batch, its row locked: a gateway's batch finds a run it attached, by the
  # gateway and the run's id, and opens none; it finds a run of its own workspace that is
  # not one through it only to be refused with that run's code. Any other key's batch
  # finds its workspace's run, or opens it.
  #
  # A batch whose subject is the run id of a run of a workspace's queue
  # (`dispatch_runs.run_id`, unique on the instance, in any of its states), from a key that
  # does not reach a run under that id, is `{:error, :run_id_used}`, before or after the
  # claim, as its registration would be (`Apiary.Runs.Registration.register/3`): such a
  # run is registered only by its claim, so no batch opens it, and nothing of the batch,
  # the delivery included, is stored. A key reaches the run when it is a key of the run's
  # workspace, or a gateway's that may serve the run's workspace
  # (`Apiary.Access.may_serve?/2`), at the workspace's level or the organisation's.
  # Before the claim there is no run, so no key reaches one. After it, a key that
  # reaches the run keeps the answer it had: the gateway that attached it is taken,
  # another key of its workspace, the pool's included, and another gateway that may serve
  # its workspace are `wrong_gateway`, and a run whose events were pruned is `410`. Left
  # out of the moduledoc by name, as the queue is left out of the documentation at `/docs`
  # (`Apiary.Dispatches.DispatchRun`): it says "a run id the instance gave a run itself".
  defp held(
         %AccessKey{node: %Nodes.Node{kind: :gateway} = gateway} = access_key,
         batch,
         _meta,
         _now
       ) do
    run =
      Repo.one(Sender.run_query(access_key, batch.subject, lock: true)) ||
        own_run(access_key, batch)

    if is_nil(run) and not reaches_queued?(gateway, batch.subject),
      do: {:error, :run_id_used},
      else: run
  end

  defp held(access_key, batch, meta, now) do
    cond do
      run = workspace_run(access_key, batch) -> run
      queued?(batch.subject) -> {:error, :run_id_used}
      true -> upsert_run(access_key, batch, meta, now)
    end
  end

  # The run of this id in the key's workspace, its row locked; nil for none. A queued
  # run's record, which no claim registered, is no run here (`Run.registered/0`): a batch
  # for it is a batch for a run of the queue.
  defp workspace_run(access_key, batch) do
    Repo.one(
      from r in Run.registered(),
        where: r.workspace_id == ^access_key.workspace_id and r.node_run_id == ^batch.subject,
        lock: "FOR UPDATE"
    )
  end

  # Whether a run of a workspace's queue, on the whole instance, has this run id.
  defp queued?(run_id), do: Repo.exists?(from d in DispatchRun, where: d.run_id == ^run_id)

  # For a gateway's batch that finds no run: true when no run of the queue has this run id,
  # so the batch is answered as before (`wrong_gateway`), and when the run registered for
  # it by its claim is in a workspace the gateway may serve; false otherwise, the run not
  # claimed yet among them.
  defp reaches_queued?(gateway, run_id) do
    held =
      Repo.one(
        from d in DispatchRun,
          where: d.run_id == ^run_id,
          left_join: r in subquery(Run.registered()),
          on: r.dispatch_run_id == d.id,
          left_join: w in Workspace,
          on: w.id == r.workspace_id,
          select: {d.id, w}
      )

    case held do
      nil -> true
      {_id, nil} -> false
      {_id, %Workspace{} = workspace} -> Access.may_serve?(gateway, workspace)
    end
  end

  # A run of the gateway key's own workspace, none for a key with no workspace, an
  # organisation-level gateway's.
  defp own_run(%AccessKey{workspace_id: nil}, _batch), do: nil

  defp own_run(access_key, batch) do
    Repo.one(
      from r in Run.registered(),
        where: r.workspace_id == ^access_key.workspace_id and r.node_run_id == ^batch.subject
    )
  end

  # The run's organisation and workspace, for a run through a gateway, whose key may be of
  # another place: out of use is refused as a key of it would be. A feature is the
  # instance's: one the instance does not have is refused as a path that does not exist.
  defp place_refusal(run, access_key) do
    cond do
      not Run.through_gateway?(run) ->
        :ok

      not AccessKeys.place_in_use?(run.organisation_id, run.workspace_id) ->
        {:error, :unauthorized}

      true ->
        run
        |> Sender.place_key(access_key)
        |> Scope.for_access_key()
        |> Scope.for_run(Run.kept_features(run))
        |> may_post()
    end
  end

  defp result(status, run) do
    %{
      status: status,
      run: run,
      inserted: 0,
      duplicates: 0,
      conflicts: 0,
      repeated: false,
      end: nil
    }
  end

  # Two first batches of one run may arrive at once: the insert that loses waits
  # for the one that wins and inserts nothing, and the read after it sees the row.
  # The read locks the row for the rest of the transaction. The run's number locks the
  # workspace's counter until the transaction ends, and an insert that does nothing returns
  # its number to the counter.
  defp upsert_run(access_key, batch, meta, now) do
    workspace = %Workspace{
      id: access_key.workspace_id,
      organisation_id: access_key.organisation_id
    }

    {inserted, _rows} =
      insert_run(access_key, batch, meta, Number.next(workspace, access_key.node), now)

    if inserted == 0, do: Number.give_back(workspace)

    Repo.one!(
      from r in Run,
        where: r.workspace_id == ^access_key.workspace_id and r.node_run_id == ^batch.subject,
        lock: "FOR UPDATE"
    )
  end

  defp insert_run(access_key, batch, meta, number, now) do
    PublicId.Insert.insert_all(
      Run,
      [
        Map.merge(
          %{
            id: Ecto.UUID.generate(),
            public_id: Run.new_public_id(),
            number: number,
            organisation_id: access_key.organisation_id,
            workspace_id: access_key.workspace_id,
            node_run_id: batch.subject,
            access_key_id: access_key.id,
            state: "pending",
            features: Apiary.Features.recorded(),
            forager_version: meta[:forager_version],
            contract_version: meta.contract_version,
            inserted_at: now,
            updated_at: now
          },
          placement(access_key, meta)
        )
      ],
      on_conflict: :nothing,
      conflict_target: [:workspace_id, :node_run_id]
    )
  end

  # The delivery is inserted first with nothing counted, so a delivery id seen
  # before is known before any event is touched. It is the run's workspace's, whichever
  # key posted it. A batch that named no delivery id is stored with none, and never
  # conflicts: its events are deduplicated by their ids alone.
  defp new_delivery?(row_id, access_key, run, batch, meta, delivery_id, now, status \\ 202) do
    {count, _} =
      Repo.insert_all(
        Delivery,
        [
          %{
            id: row_id,
            organisation_id: run.organisation_id,
            workspace_id: run.workspace_id,
            access_key_id: access_key.id,
            node_delivery_id: delivery_id,
            node_run_id: batch.subject,
            received_at: now,
            event_count: length(batch.events),
            inserted_count: 0,
            status: status,
            run_configuration_digest: run_configuration(meta),
            node_instance_id: placement(access_key, meta).node_instance_id
          }
        ],
        on_conflict: :nothing,
        conflict_target: [:access_key_id, :node_delivery_id]
      )

    count == 1
  end

  defp record_delivery(_row_id, 0), do: :ok

  defp record_delivery(row_id, inserted) do
    Repo.update_all(from(d in Delivery, where: d.id == ^row_id), set: [inserted_count: inserted])
  end

  defp insert_events(run, batch, instance_id, now) do
    rows =
      Enum.map(batch.events, fn event ->
        %{
          id: Ecto.UUID.generate(),
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: run.id,
          sequence: event.sequence,
          node_event_id: event.event_id,
          type: event.type,
          time: event.time,
          data: event.data,
          received_at: now,
          node_instance_id: instance_id
        }
      end)

    # In sequence order, so two deliveries that overlap take their locks in the
    # same order; in chunks, far under the parameters one statement may carry.
    {inserted, stored} =
      rows
      |> Enum.sort_by(& &1.sequence)
      |> Enum.chunk_every(@insert_chunk)
      |> Enum.reduce({0, []}, fn chunk, {count, stored} ->
        {inserted, returned} =
          Repo.insert_all(Event, chunk,
            on_conflict: :nothing,
            returning: [:node_event_id, :type],
            log: false
          )

        {count + inserted, returned ++ stored}
      end)

    skipped = length(rows) - inserted
    conflicts = if skipped > 0, do: conflicts(run, rows, stored), else: 0
    {inserted, skipped - conflicts, conflicts, MapSet.new(stored, & &1.type)}
  end

  # The build of the run of the queue `building`, locked by `lock_building/1`, is over at
  # `now` when this batch stored the run's first session start, in the same
  # transaction: from its commit, the run builds for no run that waits on it
  # (`Apiary.Environments.held/1`), as its push ends (`Apiary.Registry.RunAccess`). A
  # duplicate or a conflict stored nothing, and sets nothing. Its `updated_at` stays, as
  # a run that ended keeps when it ended there (`Apiary.Dispatches.Settle`). A run with a
  # stored report of the image, in this batch or an earlier one, sets nothing here: the
  # runs held on the build wait until the report's record commits, and are then given
  # the image (`Apiary.Dispatches.Built`). The registered run is locked, so a report
  # another batch stored before this one is read here.
  defp build_over(%Run{id: run_id, dispatch_run_id: id}, id, types, now) when is_binary(id) do
    if MapSet.member?(types, @session_started) and not reported?(run_id) do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^id and is_nil(d.build_over_at)),
          set: [build_over_at: now]
        )
    end

    :ok
  end

  defp build_over(%Run{}, _building, _types, _now), do: :ok

  defp reported?(run_id),
    do:
      Repo.exists?(
        from e in Event, where: e.run_id == ^run_id and e.type == ^Apiary.Dispatches.Built.type()
      )

  # An event that was not inserted is a duplicate when the workspace holds the same id
  # in the same run at the same sequence, and a conflict otherwise: its id is
  # another run's, or its sequence is another event's.
  defp conflicts(run, rows, stored) do
    stored = MapSet.new(stored, & &1.node_event_id)
    skipped = Enum.reject(rows, &MapSet.member?(stored, &1.node_event_id))
    ids = Enum.map(skipped, & &1.node_event_id)

    held =
      Repo.all(
        from(e in Event,
          where: e.workspace_id == ^run.workspace_id and e.node_event_id in ^ids,
          select: {e.node_event_id, {e.run_id, e.sequence}}
        ),
        log: false
      )
      |> Map.new()

    Enum.count(skipped, fn row ->
      Map.get(held, row.node_event_id) != {row.run_id, row.sequence}
    end)
  end

  defp count(run, inserted, run_configuration, now) do
    set =
      [updated_at: now] ++
        if(inserted > 0, do: [last_event_at: now], else: []) ++
        if(run_configuration,
          do: [reported_run_configuration_digest: run_configuration],
          else: []
        )

    {1, [run]} =
      Repo.update_all(from(r in Run, where: r.id == ^run.id, select: r),
        inc: [event_count: inserted],
        set: set
      )

    run
  end

  defp placement(access_key, meta), do: Nodes.placement(access_key.node, meta[:instance_id])

  defp run_configuration(meta) do
    case meta[:run_configuration] do
      digest when is_binary(digest) -> if Regex.match?(@digest, digest), do: digest
      _ -> nil
    end
  end

  # The node's delivery id when it is a UUID in its text form, 36 characters; nil when the
  # batch gave none or another value, a UUID's 16 raw bytes among them.
  defp delivery_id(meta) do
    with id when byte_size(id) == 36 <- meta[:delivery_id],
         {:ok, id} <- Ecto.UUID.cast(id) do
      id
    else
      _ -> nil
    end
  end

  # Bookkeeping on the key, after the commit: it never fails the delivery. The key's
  # last heartbeat is the projector's (`Apiary.Runs.Projector`), by the heartbeat's own
  # time.
  defp touch(access_key, meta, now) do
    AccessKeys.touch_delivery(access_key, %{
      last_used_at: now,
      last_forager_version: meta[:forager_version],
      last_contract_version: meta.contract_version
    })
  rescue
    _exception -> :ok
  catch
    _kind, _reason -> :ok
  end

  defp log_conflicts(result) do
    run = if result.run, do: result.run.id

    Logger.warning(
      "a delivery held #{result.conflicts} event(s) that collide with stored ones; dropped",
      run: run
    )
  end
end

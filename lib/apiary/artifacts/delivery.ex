defmodule Apiary.Artifacts.Delivery do
  @moduledoc false

  # Where the delivery of a version to an adapter stands, stored on the version
  # (`Apiary.Artifacts.Version`: `delivery`, `delivery_reply`, `delivery_failure` and
  # `delivery_at`). A delivery is one `change_request` entry of the adapter's change feed,
  # for the version's target, and the entries that write it again when only `handed_over`
  # or `verification` changes (`Apiary.Artifacts.Handover`).
  #
  # A version's target and type are those of its artifact: an artifact is unique per work
  # item, type and name, and a delivered output's name is the target's, so the
  # versions of one artifact are the versions for one target and type.
  #
  # ## Sending: `stored/4` and `approved/2`
  #
  # A version of a type that the run's process version marks `deliver`
  # (`Apiary.Processes.delivered_entries/1`), pushed by a run whose access level is
  # `write` (`Apiary.Runs.Cancel.write_access?/1`), in a workspace of any domain, gets its
  # entry built (`Apiary.Artifacts.ChangeEntry`) and checked when the push stores it
  # (`stored/4`), whatever its `send`. A version of a run with a lower level gets no entry, and its
  # `delivery` stays nil: the run contract has `deliver` on a `write` run alone.
  #
  # The run's target is the target it runs in (`Apiary.Runs.Target.dispatched/1`). The
  # entry's `target` is that target as the contracts write it
  # (`Apiary.Runs.Target.document/1`), from the workspace's row of it where there is one,
  # never the stored text. A version whose stored `target.collection` is another
  # collection is marked `failed`, `invalid`, at `#/target`. So is a version whose entry
  # fails the contract's check (`Apiary.Adapters.ChangeRequest.validate/1`), or whose
  # entry's members are longer as jsonb text than the feed's check takes
  # (`stored_size/1`), before any gate (`record_invalid/2`). A version whose stored content
  # has no `target` gets no entry, and its `delivery` stays nil. Neither does a version for
  # the collection of the change request that the work item was taken in from
  # (`to_source?/2`): the run writes to that change request, and the version is the record
  # of what it wrote. A type whose `send` is `end_of_run` is sent then; one whose `send`
  # is `after_gate` is sent when an approval at a gate covers the version (`approved/2`),
  # built and checked again, while its `delivery` is nil.
  #
  # To send, the adapter is that of the run's target. Then, in the caller's transaction:
  #
  #   * no adapter, or an adapter gone: `delivery` `failed`, `delivery_failure`
  #     `target_removed`, and no entry;
  #   * an adapter whose source lists no `change_kinds` with the version's type: no entry,
  #     and `delivery` stays nil, as the contract has it: the change stays in Qory Apiary;
  #   * no collection of the adapter with the target that is live, on a connected
  #     connection and assigned to the version's workspace, the check that ends a run
  #     `target_access_gone` (`Apiary.Runs.RunCredentials`), or no row of the target in the
  #     workspace: `delivery` `failed`, `delivery_failure` `target_removed`, no entry;
  #   * else `delivery` `sent`, `delivery_adapter_id` the adapter, `delivery_collection_ref`
  #     the entry's `target.collection`, `delivery_at` the time, and the entry appended to
  #     the adapter's change feed (`Apiary.Adapters.Feed.append/2`), with the entry's number
  #     as `delivery_seq` and its `handed_over` as `delivery_handed_over`. The version's
  #     `change_request_id` is its row (`Apiary.ChangeRequests.for_version/2`): the open
  #     row that the artifact's newest sent version has, or a new one.
  #
  # The entry's `previous` reads only versions of that row (`previous/2`). The first entry
  # of a row has no `previous`, so the entry after an accepted or closed change request
  # asks for a new one.
  #
  # The entry's `handed_over` is whether the work item is handed over for review when the
  # entry is built (`Apiary.Artifacts.Handover.handed_over?/1`). For a version an approval
  # sends, it is whether the work item is handed over once the approval moves it on
  # (`Apiary.Artifacts.Handover.handed_over_after_gate?/1`), so an approval into the
  # marked stage sends one entry, with `true`.
  #
  # The entry's `verification` is the outcome of the target's approved verification when
  # the entry is built (`Apiary.Artifacts.ChangeOutcome.current/2`), left out for none. An
  # approval is stored before it sends, so the entries it sends have the outcome that it
  # approves.
  #
  # Each write sets a version only while its `delivery` is nil, so a version is sent once.
  # The version stores the adapter and the collection, not the workspace's row of the
  # target: a take in again into another workspace moves the version, and the adapter's
  # reply still finds it (`find_sent/3`).
  # The callers hold the work item `FOR UPDATE`, and the feed's counter row comes after it,
  # as the lock order has it (`Apiary.Adapters.Collections`).
  #
  # ## Replies: `delivered/2` and `failed/2`
  #
  # An adapter's reply or failure report is stored on the version while its `delivery` is
  # `sent`: the first one for the newest entry is kept. Both hold the version's work item
  # `FOR UPDATE` first, and then write the entry again where the work item's handover or
  # the outcome of its verification changed while the entry waited for its reply
  # (`Apiary.Artifacts.Handover.sync/1`).
  # A reply with an address also sets the `url` and `external_ref` of the version's row
  # (`Apiary.ChangeRequests.addressed/2`).
  #
  # ## Sending again: `resend/2`
  #
  # A failure report keeps when the first one came since the version was last delivered
  # (`delivery_failed_at`), and a reply clears it. A failure for a reason that the version
  # does not cause, `refused`, `unreachable` or `not_permitted`, is sent again on each
  # periodic check of the target's collection by its adapter, the first part of a listing
  # of changes seen (`Apiary.ChangeRequests.Seen`), for 24 hours from the first report
  # (`resend_due?/2`): the entry is written again as `Apiary.Artifacts.Handover.resend/3`
  # writes it, with the work item's `handed_over` and outcome then. So is an entry written
  # again for a new `handed_over` or a new outcome whose delivery fails so. Any other
  # failure is not sent again.
  # A version that failed before `delivery_failed_at` existed has it nil: its `delivery_at`,
  # the time of its failure report, counts as the first report (`first_failed_at/1`), and
  # the write again stores it in `delivery_failed_at`.

  import Ecto.Query, only: [dynamic: 2, from: 2]

  require Logger

  alias Apiary.Adapters.{ChangeRequest, Collection, Connection, Feed}
  alias Apiary.Artifacts.{ChangeEntry, ChangeOutcome, Handover, Version}
  alias Apiary.ChangeRequests
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Processes
  alias Apiary.Repo
  alias Apiary.Runs.{Cancel, Run, Target}
  alias Apiary.WorkItems.WorkItem

  # The reasons of a failure report that the version does not cause, so a send again can
  # succeed, and how long from the first report Qory Apiary sends again, in seconds.
  @resent [:refused, :unreachable, :not_permitted]
  @resend_for 24 * 60 * 60

  # The character rule of a line (`description.schema.json`, `$defs.line`): no control
  # character, no U+2028 or U+2029, no format character other than U+200C and U+200D.
  @line ~r/\A(?:[^\p{Cc}\p{Cf}\x{2028}\x{2029}]|[\x{200C}\x{200D}])*\z/u

  @doc """
  previous_address/2 is the newest address that the adapter reported for the change
  request of `version`, for the entry's `previous.address`: the `address` of the newest
  reply to another version of the change request that has one, a map as the adapter sent
  it, or nil when no such reply has an address. A reply stays on its version when a later
  delivery of that version fails, so its address still counts.

  The change request is the version's row, or, for a version not sent yet, the row it
  follows (`Apiary.ChangeRequests.current/2`). A version with neither has no previous
  address: its entry opens a change request.

  The newest reply is the one with the latest `delivery_at`, then the latest
  `inserted_at` of its version. A version with a reply and no `delivery_at` is older than
  every version with one. The version itself is left out.

  With `written_again: true`, for the entry of `version` written again
  (`Apiary.Artifacts.Handover`), the version's own reply counts too.
  """
  @spec previous_address(Version.t(), keyword) :: map | nil
  def previous_address(%Version{} = version, opts \\ []),
    do: address(row_id(version), version, Keyword.get(opts, :written_again, false))

  # The id of the row of `version`, or of the row it follows at `place`, where it is
  # sent; nil for neither.
  defp row_id(version, place \\ nil)
  defp row_id(%Version{change_request_id: id}, _place) when is_binary(id), do: id

  defp row_id(%Version{} = version, place) do
    case ChangeRequests.current(version, place) do
      %{id: id} -> id
      nil -> nil
    end
  end

  defp address(nil, _version, _written_again?), do: nil

  defp address(row_id, %Version{id: id}, written_again?) do
    which = if written_again?, do: true, else: dynamic([v], v.id != ^id)

    reply =
      Repo.one(
        from v in Version,
          where: v.change_request_id == ^row_id,
          where: fragment("jsonb_typeof(? -> 'address') = 'object'", v.delivery_reply),
          where: ^which,
          order_by: [desc_nulls_last: v.delivery_at, desc: v.inserted_at],
          limit: 1,
          select: v.delivery_reply
      )

    reply && reply["address"]
  end

  @doc """
  stored/4 builds and checks the entry of `version`, a version of the type `type` that the
  run `dispatch_run` pushed for the held `work_item`, with its decoded `content`, in the
  push's transaction (the moduledoc). `{:ok, version}`, with its delivery as written; the
  version as it is where its type is not delivered, or the run's access level is not
  `write`.
  """
  @spec stored(Version.t(), String.t(), DispatchRun.t(), {WorkItem.t(), map | nil}) ::
          {:ok, Version.t()}
  def stored(%Version{} = version, type, %DispatchRun{} = dispatch_run, {work_item, content}) do
    with %{"deliver" => %{"send" => send}} = delivered when is_map(content) <-
           delivered_entry(dispatch_run, type),
         true <- write_run?(dispatch_run) do
      fact = Handover.handed_over?(work_item.id)
      built = built(version, delivered, content, work_item, dispatch_run.id, fact)
      checked(version, built, send == "end_of_run")
    else
      _not_sent -> {:ok, version}
    end
  end

  @doc """
  approved/2 sends the versions of the work item `work_item`, held `FOR UPDATE` by the
  caller's transaction, whose public ids are in `public_ids`, the versions an approval at
  a gate covers: each one of a type whose `send` is `after_gate` in its run's process
  version, with no `delivery` (the moduledoc). `:ok`, or `{:error, :store_unavailable}`
  when the file of one cannot be read, so that the approval is not written and nothing is
  left unsent.
  """
  @spec approved(WorkItem.t(), [String.t()]) :: :ok | {:error, :store_unavailable}
  def approved(_work_item, []), do: :ok

  def approved(%WorkItem{id: work_item_id} = work_item, public_ids) do
    Repo.all(
      from v in Version,
        join: a in assoc(v, :artifact),
        join: d in DispatchRun,
        on: d.id == v.run_id,
        where: a.work_item_id == ^work_item_id and v.public_id in ^public_ids,
        where: is_nil(v.delivery) and not v.withdrawn,
        order_by: [asc: v.inserted_at],
        select: {v, a.type, d}
    )
    |> Enum.reduce_while(:ok, fn {version, type, dispatch_run}, :ok ->
      case approved_one(version, type, dispatch_run, work_item) do
        {:ok, _version} -> {:cont, :ok}
        {:error, :store_unavailable} = error -> {:halt, error}
      end
    end)
  end

  defp approved_one(version, type, dispatch_run, work_item) do
    with %{"deliver" => %{"send" => "after_gate"}} = delivered <-
           delivered_entry(dispatch_run, type),
         true <- write_run?(dispatch_run),
         # Before the file is read: one that cannot be read stops no approval that sends
         # nothing.
         false <- to_source?(work_item, Target.dispatched(dispatch_run.id)),
         version = Repo.preload(version, files: Apiary.Artifacts.files_query()),
         {:ok, %{} = content} <- Apiary.Stages.Artifacts.stored_json(version) do
      fact = Handover.handed_over_after_gate?(work_item.id)
      checked(version, built(version, delivered, content, work_item, dispatch_run.id, fact), true)
    else
      {:error, :store_unavailable} = error -> error
      _not_sent -> {:ok, version}
    end
  end

  # The entry of the type `type` in the record of the harness commit of the run
  # (`Processes.run_record/1`), where that harness delivers the type.
  defp delivered_entry(dispatch_run, type) do
    dispatch_run
    |> Processes.run_record()
    |> Processes.delivered_entries()
    |> Enum.find(&(&1["name"] == type))
  end

  # Whether the run of the queue `dispatch_run` has the access level `write`, as its claim
  # recorded it, in a workspace of any domain (`Apiary.Runs.Cancel.write_access?/1`); false
  # for a queue with no registered run.
  defp write_run?(%DispatchRun{id: id}) do
    run = Repo.one(from r in Run, where: r.dispatch_run_id == ^id, limit: 1)
    run != nil and Cancel.write_access?(run)
  end

  @doc """
  to_source?/2 is whether `target` (`Apiary.Lingo.Domain.target/0`, its adapter and its
  collection ref) is where the change request is that `work_item` was taken in from. Qory
  Apiary sends no version of the work item there, whatever its type: the work item's runs
  write to that change request. False for a work item with a ticket, and for no target.
  """
  @spec to_source?(WorkItem.t(), map | nil) :: boolean
  def to_source?(%WorkItem{source_change_request_id: nil}, _target), do: false
  def to_source?(%WorkItem{}, nil), do: false

  def to_source?(%WorkItem{source_change_request_id: id}, %{} = target) do
    source =
      from c in ChangeRequests.ChangeRequest,
        where: c.id == ^id,
        select: {c.adapter_id, c.collection}

    Repo.one(source) == {target.adapter_id, target.collection_external_ref}
  end

  @doc """
  name/1 is the name of the artifact of a delivered type for the target collection ref
  `collection`, as qory names it: `t-` and the first 32 lower-case hexadecimal digits of
  the SHA-256 of `collection`.
  """
  @spec name(String.t()) :: String.t()
  def name(collection) when is_binary(collection) do
    "t-" <> binary_part(Base.encode16(:crypto.hash(:sha256, collection), case: :lower), 0, 32)
  end

  @doc "named?/1 is whether the artifact name `name` is one that `name/1` makes."
  @spec named?(String.t()) :: boolean
  def named?(name), do: name =~ ~r/\At-[0-9a-f]{32}\z/

  @doc """
  undelivered/2 is the names of the types that the process version `version` delivers,
  where `work_item` was taken in from a change request; [] for any other work item. Its
  runs write to that change request and may store no version of such a type, so no stage
  of the work item requires one.
  """
  @spec undelivered(WorkItem.t(), Processes.Version.t()) :: [String.t()]
  def undelivered(%WorkItem{source_change_request_id: nil}, _version), do: []

  def undelivered(%WorkItem{}, version) do
    entries = version |> Processes.harness_template() |> Processes.delivered_entries()
    Enum.map(entries, & &1["name"])
  end

  # The entry and where it goes: `{entry, adapter_id}`, `:no_target` for content with no
  # `target`, `:to_source` for content whose `target.collection` is where the work item's
  # source is (`to_source?/2`), `:other_target` for content whose `target.collection` is
  # not the run's. Its `handed_over` is `fact`.
  defp built(version, delivered, content, work_item, dispatch_run_id, fact) do
    target = Target.dispatched(dispatch_run_id)
    schema = delivered["json_schema"] || %{}

    cond do
      not match?(%{"target" => %{}}, content) ->
        :no_target

      to_source?(work_item, %{
        adapter_id: (target || work_item).adapter_id,
        collection_external_ref: content["target"]["collection"]
      }) ->
        :to_source

      target && content["target"]["collection"] != target.collection_external_ref ->
        :other_target

      true ->
        adapter_id = target && target.adapter_id

        place = %{
          adapter_id: adapter_id,
          collection_external_ref: content["target"]["collection"]
        }

        facts = %{
          change_request_id: version.public_id,
          change_kind: delivered["name"],
          work_item_title: work_item.title,
          target: target && document(version, target),
          ref: ref(work_item, adapter_id),
          previous:
            previous(version, schema, %{
              adapter_id: adapter_id,
              collection: content["target"]["collection"]
            }),
          handed_over: fact,
          outcome: ChangeOutcome.current(work_item, place)
        }

        {:ok, entry} = ChangeEntry.build(content, schema, facts)
        {entry, adapter_id}
    end
  end

  # The run's target as the contracts write it, from the workspace's row of it where there
  # is one, as a map with string keys.
  defp document(version, target) do
    row = Repo.one(Target.by_key(version.workspace_id, target), log: false)
    (row || target) |> Target.document() |> Jason.encode!() |> Jason.decode!()
  end

  # The check of a built entry, then the send where `send?`.
  defp checked(version, none, _send?) when none in [:no_target, :to_source], do: {:ok, version}

  defp checked(version, :other_target, _send?),
    do:
      invalid(
        version,
        {:error,
         %{valid: false, count: 1, errors: [%{kind: :const, instanceLocation: "#/target"}]}}
      )

  defp checked(version, {entry, adapter_id}, send?) do
    case check(entry) do
      :ok when send? -> send(version, entry, adapter_id)
      :ok -> {:ok, version}
      {:error, _summary} = refused -> invalid(version, refused)
    end
  end

  @doc """
  check/1 is `:ok` for an entry that `Apiary.Adapters.ChangeRequest.validate/1` accepts and
  whose members fit the feed's check as jsonb text, or `{:error, summary}` for the first
  of the two that refuses it.
  """
  @spec check(map) :: :ok | {:error, map}
  def check(entry), do: with(:ok <- ChangeRequest.validate(entry), do: stored_size(entry))

  # The most bytes an entry's members other than `kind` take as jsonb text, as the feed's
  # check `adapter_feed_data_check` bounds a `change_request` entry.
  @max_stored 1_400_000

  # Whether the entry fits the feed's check: Postgres writes each number of a jsonb value
  # in plain notation, so `1.5e-300`, 8 bytes in JSON, takes about 300 bytes as jsonb text,
  # and an entry within the contract's bounds can be over the check's. Such an entry is
  # refused at `#/data`, as a `data` over the contract's bound is.
  defp stored_size(entry) do
    %{rows: [[size]]} =
      Repo.query!("SELECT octet_length($1::jsonb::text)", [Map.delete(entry, "kind")], log: false)

    if size <= @max_stored,
      do: :ok,
      else:
        {:error,
         %{valid: false, count: 1, errors: [%{kind: :maxBytes, instanceLocation: "#/data"}]}}
  end

  defp invalid(version, refused) do
    case record_invalid(version, refused) do
      {:ok, version} -> {:ok, version}
      {:error, :delivery_set} -> {:ok, version}
    end
  end

  # The send of a checked entry (the moduledoc).
  defp send(version, entry, adapter_id) do
    adapter = adapter_id && Repo.get(Node, adapter_id)

    cond do
      is_nil(adapter) ->
        removed(version)

      entry["change_kind"] not in List.wrap(adapter.change_kinds) ->
        {:ok, version}

      not reached?(version, adapter_id, entry["target"]["collection"]) ->
        removed(version)

      target_row?(version, adapter_id, entry["target"]["collection"]) ->
        place = %{
          adapter_id: adapter_id,
          collection: entry["target"]["collection"],
          path: get_in(entry, ["target", "address", "path"])
        }

        sent = [
          delivery: :sent,
          delivery_adapter_id: place.adapter_id,
          delivery_collection_ref: place.collection
        ]

        case set_once(version, sent) do
          {:set, version} ->
            # After `set_once`, so a version that already has a delivery makes no row.
            row = ChangeRequests.for_version(version, place)
            {:ok, seq} = Feed.append(adapter, feed_entry(entry))

            sent = [
              delivery_seq: seq,
              delivery_handed_over: entry["handed_over"],
              change_request_id: row.id
            ]

            {1, _rows} =
              Repo.update_all(from(v in Version, where: v.id == ^version.id), set: sent)

            {:ok, struct(version, sent)}

          {:unchanged, version} ->
            {:ok, version}
        end

      true ->
        removed(version)
    end
  end

  defp removed(version) do
    {_set, version} = set_once(version, delivery: :failed, delivery_failure: :target_removed)
    {:ok, version}
  end

  @doc """
  reached?/3 is whether a collection of the adapter `adapter_id` with the target
  collection ref `collection` is live, on a connected connection, and assigned to the
  workspace of `version`.
  """
  @spec reached?(Version.t(), Ecto.UUID.t(), String.t()) :: boolean
  def reached?(version, adapter_id, collection) do
    Repo.exists?(
      from c in Collection,
        join: n in Connection,
        on: n.id == c.connection_id,
        where: c.adapter_id == ^adapter_id and c.workspace_id == ^version.workspace_id,
        where: c.target_collection_external_ref == ^collection,
        where: is_nil(c.ended_at) and n.state == :connected
    )
  end

  @doc """
  target_row?/3 is whether the workspace of `version` has a target of the adapter
  `adapter_id` and the collection ref `collection`.
  """
  @spec target_row?(Version.t(), Ecto.UUID.t(), String.t()) :: boolean
  def target_row?(version, adapter_id, collection) do
    Repo.exists?(
      Target.by_key(version.workspace_id, %{
        adapter_id: adapter_id,
        collection_external_ref: collection
      }),
      log: false
    )
  end

  # Sets `set` and `delivery_at` on `version` while its `delivery` is nil: `{:set,
  # version}` with them, or `{:unchanged, version}` for a version that has a delivery.
  defp set_once(%Version{id: id} = version, set) do
    set = [delivery_at: DateTime.utc_now()] ++ set

    case Repo.update_all(from(v in Version, where: v.id == ^id and is_nil(v.delivery)), set: set) do
      {1, _rows} -> {:set, struct(version, set)}
      {0, _rows} -> {:unchanged, version}
    end
  end

  @doc "feed_entry/1 is `entry` as `Apiary.Adapters.Feed.append/2` takes it: its members as atoms."
  @spec feed_entry(map) :: map
  def feed_entry(entry) do
    Map.new(entry, fn {member, value} -> {String.to_existing_atom(member), value} end)
  end

  # The ref of the work item's source item, where the item came through the adapter of the
  # target; nil otherwise.
  defp ref(%WorkItem{adapter_id: adapter_id, external_ref: ref}, adapter_id)
       when is_binary(adapter_id) and is_binary(ref),
       do: ref

  defp ref(_work_item, _adapter_id), do: nil

  # The entry's `previous`: the title of the newest earlier version of the version's change
  # request (`row_id/2`) that has an entry in the adapter's feed, from its stored content,
  # and the address of the newest reply (`previous_address/2`); nil where neither is
  # there, and for a version that follows no row. Where the store cannot read
  # that version's file, the title is left out, with a warning in the log: an adapter keeps
  # the current title of a change request whose entry has none.
  defp previous(version, schema, %{} = place) do
    case row_id(version, place) do
      nil -> nil
      row_id -> previous_of(version, schema, row_id)
    end
  end

  defp previous_of(version, schema, row_id) do
    sent =
      Repo.one(
        from(v in Version,
          where: v.change_request_id == ^row_id and v.number < ^version.number,
          # A failure leaves the entry in the feed: an adapter's failure report, or a
          # failed write again (`Apiary.Artifacts.Handover`). A version sent before
          # `delivery_seq` existed has none.
          where: not is_nil(v.delivery_seq) or v.delivery in [:sent, :delivered],
          order_by: [desc: v.number],
          limit: 1,
          preload: [files: ^Apiary.Artifacts.files_query()]
        )
      )

    content =
      case sent && Apiary.Stages.Artifacts.stored_json(sent) do
        {:ok, content} ->
          content

        {:error, :store_unavailable} ->
          Logger.warning(
            "change request sent with no previous title, previous version unreadable " <>
              "version=#{version.public_id} previous_version=#{sent.public_id}"
          )

          nil

        nil ->
          nil
      end

    previous =
      %{}
      |> put_given("title", ChangeEntry.title(content, schema))
      |> put_given("address", address(row_id, version, false))

    if previous == %{}, do: nil, else: previous
  end

  defp put_given(map, _key, nil), do: map
  defp put_given(map, key, value), do: Map.put(map, key, value)

  @doc """
  record_invalid/2 stores that the entry for `version` failed Qory Apiary's check, so
  nothing is sent: `result` is what `Apiary.Adapters.ChangeRequest.validate/1` returned
  for the entry. For `{:error, summary}` it sets `delivery` to `:failed`,
  `delivery_failure` to `:invalid`, `delivery_detail` to the places that the check
  refused and `delivery_at` to the time, and returns the version with them. For `:ok` it changes nothing and returns the version. A version that already
  has a `delivery` is left as it is and gets `{:error, :delivery_set}`, so a delivery that
  was sent, or a reply that was stored, is not overwritten. The run is not stopped: only
  the delivery fails.

  `delivery_detail` is the `instanceLocation` of the first error of the summary that is
  not the entry itself, a JSON Pointer after `#`, such as `#/title`, or `#` when every
  error is at the entry, as for a missing member. It has the bounds of `detail` in
  `changes-failed.schema.json`: a member name with a control character or a format
  character (other than U+200C and U+200D) ends the pointer before it, and the pointer is
  cut to 1000 characters.
  """
  @spec record_invalid(Version.t(), :ok | {:error, map}) ::
          {:ok, Version.t()} | {:error, :delivery_set}
  def record_invalid(%Version{} = version, :ok), do: {:ok, version}

  def record_invalid(%Version{id: id} = version, {:error, %{valid: false, errors: errors}}) do
    at = DateTime.utc_now()
    detail = detail(errors)

    {count, _rows} =
      Repo.update_all(
        from(v in Version, where: v.id == ^id and is_nil(v.delivery)),
        set: [
          delivery: :failed,
          delivery_failure: :invalid,
          delivery_detail: detail,
          delivery_at: at
        ]
      )

    case count do
      1 ->
        {:ok,
         %{
           version
           | delivery: :failed,
             delivery_failure: :invalid,
             delivery_detail: detail,
             delivery_at: at
         }}

      0 ->
        {:error, :delivery_set}
    end
  end

  @doc """
  detail/1 is the first place of `errors`, those of a summary of
  `Apiary.Adapters.ChangeRequest.validate/1`, that is not the entry, as `delivery_detail`
  has it (`record_invalid/2`). The check counts code points, not graphemes, so the cut
  counts them too.
  """
  @spec detail([map]) :: String.t()
  def detail(errors) do
    errors
    |> Enum.map(& &1.instanceLocation)
    |> Enum.find("#", &(&1 != "#"))
    |> String.split("/")
    |> Enum.take_while(&Regex.match?(@line, &1))
    |> Enum.join("/")
    |> String.codepoints()
    |> Enum.take(1000)
    |> Enum.join()
  end

  @doc """
  find_sent/3 is the version that the adapter `adapter_id` has an entry for, as an adapter's
  report names it: the version whose `public_id` is `change_request_id`, whose `delivery` is
  `:sent`, and whose `delivery_adapter_id` is that adapter and `delivery_collection_ref`
  is `collection`, in whatever workspace the version is now; nil for any other case, an
  unknown id, another adapter's version, a version not sent and a version whose adapter's
  row is gone included.
  """
  @spec find_sent(Ecto.UUID.t(), String.t(), String.t()) :: Version.t() | nil
  def find_sent(adapter_id, change_request_id, collection),
    do: Repo.one(sent(adapter_id, change_request_id, collection))

  @doc """
  delivered/2 stores the reply `report` of the adapter `adapter_id`
  (`Apiary.Adapters.ChangeReport.submitted/1`) on the version it is about: `delivery` is
  `:delivered`, `delivery_reply` is the report's reply (its `action`, `address`, `data` and
  `applied`, those the adapter sent, as sent), `delivery_at` the time, and
  `delivery_failed_at` nil. A reply with no
  `address` keeps the `address` of the reply stored before it, so the version keeps the
  address of the newest reply that has one. A reply with an `address` sets the `url` and
  `external_ref` of the version's change request (`Apiary.ChangeRequests.addressed/2`),
  and what follows a fold runs once the reply is stored (`Apiary.ChangeRequests.folded/1`).
  With no fold, a change of the change request's `url`, `external_ref` or `state` is told
  then (`Apiary.ChangeRequests.broadcast/1`). Every stored reply is told on the work item's
  topic (`Apiary.WorkItems.topic/1`) as `{:work_items_changed, [public_id]}`.
  The output list shows `applied` (`Apiary.Outputs.delivery/3`). It writes only
  while the version is `:sent` (`find_sent/3`), under its work item's lock, so the first
  stored result for an entry wins; then it writes the entry again where the work item's
  handover or outcome changed meanwhile (`Apiary.Artifacts.Handover.sync/1`).
  `{:ok, :stored}`, or `{:ok, :ignored}` and no change for any other case: a report sent
  again, or late, is never an error.
  """
  @spec delivered(Ecto.UUID.t(), map) :: {:ok, :stored | :ignored}
  def delivered(adapter_id, %{change_request_id: id, collection: collection, reply: reply}) do
    store(
      adapter_id,
      id,
      collection,
      fn version ->
        [
          delivery: :delivered,
          delivery_reply: kept_address(reply, version.delivery_reply),
          delivery_at: DateTime.utc_now(),
          delivery_failed_at: nil
        ]
      end,
      address: reply["address"]
    )
  end

  # The reply, with the stored reply's `address` where the reply has none.
  defp kept_address(%{"address" => _address} = reply, _stored), do: reply

  defp kept_address(reply, %{"address" => address}) when is_map(address),
    do: Map.put(reply, "address", address)

  defp kept_address(reply, _stored), do: reply

  @doc """
  failed/2 stores the failure `report` of the adapter `adapter_id`
  (`Apiary.Adapters.ChangeReport.failed/1`) on the version it is about: `delivery` is
  `:failed`, `delivery_failure` is the reason, `delivery_detail` is the adapter's detail, nil
  for none, `delivery_at` the time, and `delivery_failed_at` the time where it is nil
  (`resend/2`). Otherwise as `delivered/2`, except that an entry
  written again that then finds the target gone leaves the report as it is
  (`Apiary.Artifacts.Handover.sync/2`, `:reported`).
  """
  @spec failed(Ecto.UUID.t(), map) :: {:ok, :stored | :ignored}
  def failed(adapter_id, %{change_request_id: id, collection: collection} = report) do
    store(
      adapter_id,
      id,
      collection,
      fn version ->
        now = DateTime.utc_now()

        [
          delivery: :failed,
          delivery_failure: report.reason,
          delivery_detail: report.detail,
          delivery_at: now,
          delivery_failed_at: version.delivery_failed_at || now
        ]
      end,
      reported: true
    )
  end

  @doc """
  resend_due?/2 is whether the delivery of `version` is to be sent again at `now`: it
  failed for a reason that the version does not cause (`refused`, `unreachable` or
  `not_permitted`), and
  the first report of that failure (`first_failed_at/1`) came less than 24 hours before
  `now`.
  """
  @spec resend_due?(map, DateTime.t()) :: boolean
  def resend_due?(%{delivery: :failed, delivery_failure: reason} = version, now)
      when reason in @resent do
    case first_failed_at(version) do
      %DateTime{} = at -> DateTime.diff(now, at) < @resend_for
      nil -> false
    end
  end

  def resend_due?(_version, _now), do: false

  @doc """
  first_failed_at/1 is when the first failure report for the delivery of `version` came:
  its `delivery_failed_at`, or, for a version that failed for a reason sent again
  (`resend_due?/2`) before that column existed, its `delivery_at`, the time of that
  report. nil for none.
  """
  @spec first_failed_at(map) :: DateTime.t() | nil
  def first_failed_at(%{delivery_failed_at: %DateTime{} = at}), do: at

  def first_failed_at(%{delivery: :failed, delivery_failure: reason, delivery_at: at})
      when reason in @resent,
      do: at

  def first_failed_at(_version), do: nil

  @doc """
  standing/2 is where the delivery of `version` stands at `now`, as a row of the version
  says it: `:trying` while it is to be sent again (`resend_due?/2`) or sent again and not
  answered yet, `:not_delivered` for any other failure, nil for every other version.
  """
  @spec standing(map, DateTime.t()) :: :trying | :not_delivered | nil
  def standing(%{delivery: :sent, delivery_failed_at: %DateTime{}}, _now), do: :trying

  def standing(%{delivery: :failed} = version, now),
    do: if(resend_due?(version, now), do: :trying, else: :not_delivered)

  def standing(_version, _now), do: nil

  @doc """
  resend/2 sends again each delivery to the collection ref `collection` of the adapter
  `adapter_id` that is due (`resend_due?/2`), on the adapter's periodic check of that
  collection (the moduledoc): for each work item, in its transaction, with the work item
  held `FOR UPDATE` (`Apiary.Artifacts.Handover.resend/3`). The pages of each work item
  with an entry written are told it changed. `:ok`.
  """
  @spec resend(Ecto.UUID.t(), String.t()) :: :ok
  def resend(adapter_id, collection) do
    since = DateTime.add(DateTime.utc_now(), -@resend_for, :second)

    work_items =
      Repo.all(
        from v in Version,
          join: a in assoc(v, :artifact),
          where: v.delivery == :failed and v.delivery_failure in ^@resent,
          where: coalesce(v.delivery_failed_at, v.delivery_at) > ^since,
          where:
            v.delivery_adapter_id == ^adapter_id and v.delivery_collection_ref == ^collection,
          distinct: true,
          select: a.work_item_id
      )

    for work_item_id <- work_items do
      {:ok, {count, work_item}} =
        Repo.transact(fn ->
          work_item = hold(work_item_id)
          {:ok, {Handover.resend(work_item_id, adapter_id, collection), work_item}}
        end)

      if count > 0, do: told(work_item)
    end

    :ok
  end

  defp hold(work_item_id) do
    Repo.one!(
      from w in WorkItem,
        where: w.id == ^work_item_id,
        lock: "FOR UPDATE",
        select: %{id: w.id, workspace_id: w.workspace_id, public_id: w.public_id}
    )
  end

  # The version is found, its work item held `FOR UPDATE`, and the version read again
  # under that lock, so a reply and an entry written again for it never cross. With
  # `reported: true`, the sync is told the version whose failure report it just stored.
  # With `address`, the address of the adapter's reply, the version's row gets it. Once a
  # result is stored, the pages of the work item are told it changed (`told/1`).
  defp store(adapter_id, id, collection, set, opts) do
    fn ->
      with %Version{} = found <- find_sent(adapter_id, id, collection),
           %{id: work_item_id} = work_item <- hold_work_item(found),
           %Version{} = version <- find_sent(adapter_id, id, collection),
           {1, _rows} <-
             Repo.update_all(
               from(v in Version, where: v.id == ^version.id and v.delivery == :sent),
               set: set.(version)
             ) do
        before = row(version)
        addressed = ChangeRequests.addressed(version.change_request_id, opts[:address])
        row = row(version)
        reported = if opts[:reported], do: [reported: version.id], else: []
        :ok = Handover.sync(work_item_id, reported)
        {:ok, {:stored, addressed, if(shown(row) != shown(before), do: row), work_item}}
      else
        _ignored -> {:ok, :ignored}
      end
    end
    |> Repo.transact()
    |> case do
      {:ok, {:stored, {:folded, change_request_id}, _row, work_item}} ->
        :ok = ChangeRequests.folded(change_request_id)
        told(work_item)

      {:ok, {:stored, :ok, changed, work_item}} ->
        if changed, do: ChangeRequests.broadcast(changed)
        told(work_item)

      {:ok, :ignored} ->
        {:ok, :ignored}
    end
  end

  # The change request of `version`, or nil.
  defp row(%Version{change_request_id: nil}), do: nil
  defp row(%Version{change_request_id: id}), do: Repo.get(ChangeRequests.ChangeRequest, id)

  # What of a change request its adapter's reply can change.
  defp shown(row), do: row && Map.take(row, [:url, :external_ref, :state])

  # Tells the pages of the work item that it changed, on its workspace's topic
  # (`Apiary.WorkItems.topic/1`), as a stored result changes its output list.
  defp told(%{workspace_id: workspace_id, public_id: public_id}) do
    Phoenix.PubSub.broadcast(
      Apiary.PubSub,
      Apiary.WorkItems.topic(workspace_id),
      {:work_items_changed, [public_id]}
    )

    {:ok, :stored}
  end

  # The work item of `version`'s artifact, held `FOR UPDATE`: its id, workspace id and
  # public id.
  defp hold_work_item(%Version{artifact_id: artifact_id}) do
    Repo.one(
      from w in WorkItem,
        join: a in Apiary.Artifacts.Artifact,
        on: a.work_item_id == w.id,
        where: a.id == ^artifact_id,
        lock: fragment("FOR UPDATE OF ?", w),
        select: %{id: w.id, workspace_id: w.workspace_id, public_id: w.public_id}
    )
  end

  defp sent(adapter_id, change_request_id, collection) do
    from v in Version,
      where: v.public_id == ^change_request_id and v.delivery == :sent,
      where: v.delivery_adapter_id == ^adapter_id and v.delivery_collection_ref == ^collection
  end
end

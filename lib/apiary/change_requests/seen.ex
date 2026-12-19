defmodule Apiary.ChangeRequests.Seen do
  @moduledoc false

  # What adapters report with `POST /v1/changes-seen` (the integration contract's
  # `changes-seen.schema.json`, vendored under `priv/contract/integration/`): the change
  # requests of one collection, as they are at the adapter's system.
  #
  # ## Reading the body: `read/1`
  #
  # The body is a decoded map that has no member twice at any depth
  # (`Apiary.Adapters.Wire.decode/1`). The schema checks it, and ignores a member that it
  # does not define. The schema's pattern of `must_understand` lists each member that the
  # schema defines, and Qory Apiary reads each of them, so a `must_understand` with any
  # other pointer is refused by the schema. The changes are counted before the schema
  # reads them. Nothing is cut, and no value that was sent goes into an error. A ref that
  # the body names twice is taken once, as the body names it last.
  #
  # ## The answers: `post/2`
  #
  # In the contract's order: `{:error, :forbidden}` for a key that may not post
  # (`changes_seen.post`); the refusals of `Apiary.Adapters.Collections.resolve_seen/3`;
  # `{:error, :invalid}` for a listing's part that disagrees with the parts before it;
  # else `{:ok, :accepted}`, whether or not the report changed anything.
  #
  # ## What a report writes
  #
  # A change request that Qory Apiary does not hold becomes a seen row
  # (`Apiary.ChangeRequests.ChangeRequest`), `open`. One that it holds, a run's or a seen
  # one, takes what the report has (`ChangeRequest.seen_changeset/2`), unless the report's
  # `time` is older than the `time` of the report it has. The state never changes here:
  # only the events `change.accepted` and `change.closed` end a change request
  # (`Apiary.Facts`). A row of another organisation, which had the collection before, is
  # left as it is, and a warning with its public id is logged.
  #
  # A listing, complete or not, closes and removes nothing: its bookkeeping
  # (`Apiary.ChangeRequests.Listing`), kept for a day (`purge_listings/1`), only refuses a
  # part that disagrees with the others. A listing is the adapter's periodic check of the
  # collection: once the transaction of its first part has committed, the failed
  # deliveries to the collection that are due are sent again
  # (`Apiary.Artifacts.Delivery.resend/2`). A listing that is not complete counts too, as
  # an adapter sends none complete while it skips a change request.
  #
  # Once the transaction has committed, the links of each change request it wrote are
  # recomputed (`Apiary.ChangeRequests.Matching.after_seen/1`), and the workspaces that
  # have the collection, and the work items taken in from them or linked to them, are told
  # of those where a field other than `seen_at` changed
  # (`Apiary.ChangeRequests.broadcast/1`). The report is stored, so an error there is
  # logged and the answer stays: the next report of the change request recomputes its
  # links.
  #
  # ## Locks
  #
  # In this order: the collection, `FOR SHARE`, so that it does not end meanwhile, and the
  # answer is decided again on it as it is held; a transaction lock on the listing; a
  # transaction lock on each ref of the report, in the adapter and the collection; then
  # the rows with those refs, `FOR UPDATE`, by id, the order in which a fold holds its two
  # rows (`Apiary.ChangeRequests.addressed/2`). The changes are then written in the order
  # of their refs. An insert of a ref with no row waits for a run's row that is taking the
  # ref: the row that has the ref then takes the report.

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Collections, Wire}
  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.{ChangeRequest, Listing, Matching}
  alias Apiary.Kinds.Schema
  alias Apiary.{PublicId, Repo}
  alias Apiary.Sources.Ingest

  @action :"changes_seen.post"
  @max_changes 100

  @typedoc "One change request of a report."
  @type change :: %{
          ref: String.t(),
          url: String.t(),
          change_kind: String.t(),
          title: String.t(),
          links: [String.t()],
          urls: [String.t()],
          texts: [String.t()],
          write_path: String.t() | nil,
          base_ref: String.t() | nil,
          author_name: String.t() | nil,
          created_at: DateTime.t() | nil,
          body: String.t() | nil,
          body_format: String.t() | nil
        }

  @typedoc "An adapter's report, with its changes by ref, each ref once."
  @type report :: %{
          time: DateTime.t(),
          collection_ref: String.t(),
          changes: [change],
          listing:
            %{id: String.t(), part: pos_integer, started_at: DateTime.t(), complete: boolean}
            | nil
        }

  @doc """
  read/1 is `{:ok, report}` for a body as the contract has it, or `:error`.
  """
  @spec read(term) :: {:ok, report} | :error
  def read(%{"changes" => changes} = body)
      when is_list(changes) and length(changes) <= @max_changes do
    root = Schema.file!(["contract", "integration", "changes-seen.schema.json"])

    with {:ok, _body} <- JSV.validate(body, root, cast: false),
         {:ok, time} <- Wire.time(body["time"]),
         {:ok, listing} <- listing(body["listing"]) do
      {:ok,
       %{
         time: time,
         collection_ref: body["collection_ref"],
         changes: by_ref(changes),
         listing: listing
       }}
    else
      _ -> :error
    end
  end

  def read(_body), do: :error

  defp listing(nil), do: {:ok, nil}
  defp listing(part), do: Wire.listing_part(part)

  # The last of a ref stays in a map.
  defp by_ref(changes) do
    changes
    |> Map.new(&{&1["ref"], change(&1)})
    |> Map.values()
    |> Enum.sort_by(& &1.ref)
  end

  defp created_at(%{"created_at" => written}) do
    {:ok, created_at} = Wire.time(written)
    created_at
  end

  defp created_at(_change), do: nil

  # An empty `body` is none, and `body_format` is of a `body`.
  defp change(change) do
    body? = change["body"] not in [nil, ""]

    %{
      ref: change["ref"],
      url: change["url"],
      change_kind: change["change_kind"],
      title: change["title"],
      links: change["links"],
      urls: change["urls"],
      texts: change["texts"],
      write_path: change["write_path"],
      base_ref: change["base_ref"],
      author_name: change["author_name"],
      created_at: created_at(change),
      body: if(body?, do: change["body"]),
      body_format: if(body?, do: change["body_format"])
    }
  end

  @doc """
  post/2 keeps `report`, sent with the key of `key_scope`, as the module says:
  `{:ok, :accepted}`, or the refusal.
  """
  @spec post(Scope.t() | nil, report) ::
          {:ok, :accepted} | {:error, Collections.refusal() | :invalid}
  def post(key_scope, %{collection_ref: ref, listing: part} = report) do
    with {:ok, {written, collection}} <-
           Repo.transact(fn ->
             with {:ok, found, _scope} <- Collections.resolve_seen(key_scope, ref, @action),
                  {:ok, collection, _scope} <- hold(key_scope, found),
                  :ok <- record(collection, part) do
               {:ok, {put(collection, report), collection}}
             end
           end) do
      for {row, _changed?} <- written,
          do: logging([row], fn -> Matching.after_seen([row.id]) end)

      case for {row, true} <- written, do: row do
        [] -> :ok
        changed -> logging(changed, fn -> ChangeRequests.broadcast(changed) end)
      end

      if match?(%{part: 1}, part), do: resend(collection)

      {:ok, :accepted}
    end
  end

  # Runs `fun` for `rows`, which are stored: an error is logged and goes no further.
  defp logging(rows, fun) do
    fun.()
  rescue
    exception ->
      Logger.error(
        "what follows an adapter's report of change requests failed: " <>
          "#{inspect(exception.__struct__)} " <>
          "change_request=#{Enum.map_join(rows, ",", & &1.public_id)}"
      )
  end

  defp hold(key_scope, %Collection{id: id}) do
    held = Repo.one(from c in Collection, where: c.id == ^id, lock: "FOR SHARE")
    Collections.verdict_seen(key_scope, held, @action)
  end

  defp record(_collection, nil), do: :ok

  defp record(%Collection{id: id} = collection, part) do
    lock(["apiary:changes-seen-listing:#{id}:#{part.id}"])

    with {:ok, listing} <- Ingest.record_part(collection, part, Listing) do
      if Ingest.completing?(listing),
        do: listing |> Ecto.Changeset.change(completed_at: DateTime.utc_now()) |> Repo.update!()

      :ok
    end
  end

  # The deliveries to the collection that are due are sent again
  # (`Apiary.Artifacts.Delivery.resend/2`). The report is stored, so an error is logged
  # and the next periodic check sends them.
  defp resend(%Collection{adapter_id: adapter_id, external_ref: collection}) do
    Apiary.Artifacts.Delivery.resend(adapter_id, collection)
  rescue
    exception ->
      Logger.error(
        "a failed delivery could not be sent again: #{inspect(exception.__struct__)} " <>
          "collection=#{collection}"
      )
  end

  # The rows that the report wrote, each with whether a field other than `seen_at` changed.
  defp put(_collection, %{changes: []}), do: []

  defp put(%Collection{} = collection, %{time: time, changes: changes}) do
    refs = Enum.map(changes, & &1.ref)
    place = "#{collection.adapter_id}:#{collection.external_ref}"
    lock(Enum.map(refs, &"apiary:changes-seen:#{place}:#{&1}"))

    held = Map.new(held(collection, refs), &{&1.external_ref, &1})

    for change <- changes,
        written = write(held[change.ref], collection, Map.put(change, :seen_at, time)),
        do: written
  end

  defp held(%Collection{} = collection, refs) do
    Repo.all(
      from c in ChangeRequest,
        where: c.adapter_id == ^collection.adapter_id,
        where: c.collection == ^collection.external_ref and c.external_ref in ^refs,
        order_by: c.id,
        lock: "FOR UPDATE",
        select_merge: %{body: c.body}
    )
  end

  # The row as written, with whether a field other than `seen_at` changed, or nil for one
  # that the report does not write.
  defp write(nil, %Collection{} = collection, change) do
    inserted =
      %ChangeRequest{
        public_id: PublicId.generate(ChangeRequest.prefix()),
        organisation_id: collection.organisation_id,
        adapter_id: collection.adapter_id,
        collection: collection.external_ref,
        external_ref: change.ref,
        path: collection.target_path,
        origin: :seen,
        opened_at: DateTime.utc_now()
      }
      |> ChangeRequest.seen_changeset(change)
      |> Repo.insert!(on_conflict: :nothing)

    # A conflict inserts nothing: the row that took the ref meanwhile takes the report, and
    # with none, the public id was taken, or that row is gone again.
    case held(collection, [change.ref]) do
      [%ChangeRequest{id: id} = row] when id == inserted.id -> {row, true}
      [row] -> write(row, collection, change)
      [] -> write(nil, collection, change)
    end
  end

  defp write(%ChangeRequest{} = row, %Collection{} = collection, change) do
    cond do
      row.organisation_id != collection.organisation_id ->
        Logger.warning(
          "change request of another organisation is not changed by a report " <>
            "change_request=#{row.public_id}"
        )

        nil

      row.seen_at && DateTime.before?(change.seen_at, row.seen_at) ->
        nil

      true ->
        changeset = ChangeRequest.seen_changeset(row, change)
        {Repo.update!(changeset), Map.delete(changeset.changes, :seen_at) != %{}}
    end
  end

  # A transaction lock on each of `names`, by key, held until the transaction ends.
  defp lock(names) do
    Repo.query!(
      """
      SELECT pg_advisory_xact_lock(keys.key) FROM (
        SELECT DISTINCT hashtextextended(n.name, 0) AS key
        FROM unnest($1::text[]) AS n(name)
        ORDER BY key
      ) AS keys
      """,
      [names]
    )

    :ok
  end

  @doc """
  purge_listings/1 deletes the bookkeeping of listings whose first part arrived more than
  a day before `now`: the number deleted.
  """
  @spec purge_listings(DateTime.t()) :: non_neg_integer
  def purge_listings(%DateTime{} = now), do: Ingest.purge_listings(now, Listing)
end

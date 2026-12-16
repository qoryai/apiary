defmodule Apiary.ChangeRequests.Matching do
  # Links change requests to work items from what the adapters reported, by the integration
  # contract's rules (its README, How the control plane links a change request to a work
  # item). `recompute/2` compares the links of one change request
  # (`Apiary.ChangeRequests.Link`) with the evidence there is now, so the order in which
  # the reports and the take ins arrive does not change the links of an open work item.
  #
  # ## The evidence
  #
  # A candidate is a work item of a workspace that has the change request's collection
  # (`Apiary.ChangeRequests.workspaces_of/1`), with a ticket, that is not undone. The
  # ticket's `url` and `key` are those that its adapter sent for the item. From the
  # strongest:
  #
  #   * `:recorded`: one of the change request's `links` is the ticket's `url`, or an open
  #     `ticket.change_linked` record of the work item has the change request's `url`;
  #   * `:address`: one of its `urls` is the ticket's `url`;
  #   * `:key`: its title or one of its texts has the ticket's key
  #     (`Apiary.ChangeRequests.KeyMatch`), for an open work item alone. The work item
  #     that is linked by `work_item_id` counts among the tickets with that key.
  #
  # An open work item is a live one (`:exploring`), and a closed one is finished. Addresses
  # are compared character for character.
  #
  # ## The links
  #
  #   * The work item of the run that opened the change request gets no link: the run
  #     links it.
  #   * A link that a member made stays, and one that a member removed stays removed.
  #   * A candidate with evidence is linked, with the strongest evidence there is.
  #   * A link with no evidence left is removed, while the change request and the work item
  #     are open. A link to a finished work item stays, and so does a link of a change
  #     request that was accepted or closed.
  #
  # An undo removes the links of a work item that becomes undone (`unlink/1`), and none is
  # made until it is taken in again.
  #
  # ## Locks
  #
  # A link's key locks its work item `FOR KEY SHARE`, which a path that holds the work item
  # `FOR UPDATE` refuses, and such a path may wait for the change request
  # (`Apiary.ChangeRequests.addressed/2`). So a recompute locks the work items first, then
  # the change request, and reads the evidence again under those locks: where it then finds
  # a work item that it does not hold, it begins again. Each recompute is a separate
  # transaction, and no function here but `unlink/1` is called inside one.
  #
  # A path that changes several links locks them `FOR UPDATE`, in the order of their ids,
  # after the work item and the change request, and before the adapter's feed counter.
  @moduledoc false

  import Ecto.Query, only: [dynamic: 2, from: 2]

  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.{ChangeRequest, KeyMatch, Link}
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.WorkItem

  @doc """
  recompute/2 makes the links of the change request `id` those that the evidence gives,
  and tells the workspaces when one changed (`Apiary.ChangeRequests.broadcast/2`). It does
  nothing for a change request that is gone.
  """
  @spec recompute(Ecto.UUID.t(), DateTime.t()) :: :ok
  def recompute(id, %DateTime{} = now \\ DateTime.utc_now()) when is_binary(id) do
    case relink(id, now) do
      {row, [_ | _] = work_item_ids} -> ChangeRequests.broadcast([row], work_item_ids)
      _none_changed -> :ok
    end
  end

  @doc """
  relink/2 is `recompute/2` that tells nobody: the change request with the ids of the work
  items whose link changed, or nil for a change request that is gone.
  """
  @spec relink(Ecto.UUID.t(), DateTime.t()) :: {ChangeRequest.t(), [Ecto.UUID.t()]} | nil
  def relink(id, %DateTime{} = now) when is_binary(id) do
    case Repo.transact(fn -> attempt(id, now) end) do
      {:ok, result} -> result
      {:error, :again} -> relink(id, now)
    end
  end

  @doc """
  after_seen/1 recomputes the links of the change requests `ids`, those that a changes-seen
  report wrote, once its transaction has committed.
  """
  @spec after_seen([Ecto.UUID.t()]) :: :ok
  def after_seen(ids) when is_list(ids) do
    now = DateTime.utc_now()
    ids |> Enum.uniq() |> Enum.each(&recompute(&1, now))
  end

  @doc """
  after_ticket_link/2 recomputes the links of the change requests with the address `url` in
  the organisation of the work item `public_id`, once a `ticket.change_linked` event of it
  is kept.
  """
  @spec after_ticket_link(String.t(), String.t()) :: :ok
  def after_ticket_link(public_id, url) when is_binary(public_id) and is_binary(url) do
    Repo.all(
      from c in ChangeRequest,
        join: w in WorkItem,
        on: w.organisation_id == c.organisation_id,
        where: w.public_id == ^public_id and c.url == ^url,
        select: c.id
    )
    |> after_seen()
  end

  @doc """
  after_take_in/1 recomputes, once the take in or the take in again of `work_item` has
  committed, the links of each change request that its ticket may change: those linked to
  it, and, of the collections that its workspace has, those that have the ticket's `url`
  among their `links` or `urls`, those whose `url` an open `ticket.change_linked` record of
  it has, and those that have the ticket's key in their title or texts, accepted and closed
  ones included. A key of any source counts, as a second open ticket with a key ends the
  other's match. It does nothing for a work item with no ticket.
  """
  @spec after_take_in(WorkItem.t()) :: :ok
  def after_take_in(%WorkItem{item_id: nil}), do: :ok

  def after_take_in(%WorkItem{id: id, workspace_id: workspace_id} = work_item) do
    linked =
      Repo.all(from l in Link, where: l.work_item_id == ^id, select: l.change_request_id)

    may_match =
      case Repo.get(Item, work_item.item_id) do
        nil ->
          []

        %Item{} = ticket ->
          rows = ChangeRequests.in_workspace_query(workspace_id)
          addressed(rows, ticket, linked_urls(id)) ++ keyed(rows, ticket)
      end

    after_seen(linked ++ may_match)
  end

  defp linked_urls(work_item_id) do
    Repo.all(
      from f in Fact,
        where: f.work_item_id == ^work_item_id and is_nil(f.change_request_id),
        where: f.kind == "ticket.change_linked" and f.state == :open,
        where: not is_nil(f.url),
        select: f.url
    )
  end

  # The ids of the `rows` that have the ticket's address, or one of `urls`.
  defp addressed(rows, %Item{url: url}, urls) do
    Repo.all(
      from c in rows,
        where:
          fragment("? @> ARRAY[?]::text[]", c.links, ^url) or
            fragment("? @> ARRAY[?]::text[]", c.urls, ^url) or c.url in ^urls,
        select: c.id
    )
  end

  # The ids of the `rows` that have the ticket's key.
  defp keyed(_rows, %Item{key: nil}), do: []

  defp keyed(rows, %Item{key: key}) do
    ticket = %{key: key, keys_unique: true, open: true}

    rows =
      Repo.all(
        from c in rows,
          where: not is_nil(c.title),
          where: ^may_have(key),
          select: map(c, [:id, :title, :texts])
      )

    for row <- rows, KeyMatch.matches(texts(row), [ticket]) != [], do: row.id
  end

  # The title and the texts of a change request, none before an adapter reported it.
  defp texts(row), do: Enum.reject([row.title | row.texts || []], &is_nil/1)

  # Whether a change request may have `key` in its title or texts: every one that has it,
  # and some that do not, which `KeyMatch` leaves out. Two code points outside ASCII fold
  # to ASCII, U+017F to `s` and U+212A to `k`; the "C" collation lowers ASCII alone.
  defp may_have(key) do
    if key =~ ~r/\A[\x00-\x7f]+\z/ do
      folded = String.downcase(key, :ascii)

      dynamic(
        [change_request: c],
        fragment(
          "position(?::text in translate(lower(concat_ws(E'\\n', ?, array_to_string(?, E'\\n')) COLLATE \"C\"), U&'\\017F\\212A', 'sk')) > 0",
          ^folded,
          c.title,
          c.texts
        )
      )
    else
      dynamic([], true)
    end
  end

  @doc """
  unlink/1 removes the links of `work_item`, which was undone, in the transaction that
  holds it `FOR UPDATE`, and gives the change requests that were linked, which the caller
  broadcasts once it commits (`Apiary.ChangeRequests.broadcast/2`). The mark of a link that
  a member removed stays.
  """
  @spec unlink(WorkItem.t()) :: [ChangeRequest.t()]
  def unlink(%WorkItem{id: id}) do
    links =
      Repo.all(
        from l in Link,
          where: l.work_item_id == ^id and is_nil(l.removed_at),
          order_by: l.id,
          lock: "FOR UPDATE"
      )

    Repo.delete_all(from l in Link, where: l.id in ^Enum.map(links, & &1.id))
    Repo.all(from c in ChangeRequest, where: c.id in ^Enum.map(links, & &1.change_request_id))
  end

  defp attempt(id, now) do
    held =
      case Repo.get(ChangeRequest, id) do
        nil -> []
        row -> row |> evidence() |> Map.keys() |> hold()
      end

    case Repo.one(from c in ChangeRequest, where: c.id == ^id, lock: "FOR UPDATE") do
      nil ->
        {:ok, nil}

      row ->
        evidence = evidence(row)

        if Map.keys(evidence) -- held == [],
          do: {:ok, {row, write(row, evidence, now)}},
          else: {:error, :again}
    end
  end

  defp hold(work_item_ids) do
    Repo.all(
      from w in WorkItem,
        where: w.id in ^work_item_ids,
        order_by: w.id,
        lock: "FOR KEY SHARE",
        select: w.id
    )
  end

  # The strongest evidence of each work item that has any, with its workspace.
  defp evidence(%ChangeRequest{} = row) do
    links = row.links || []
    urls = row.urls || []
    recorded = recorded(row)
    candidates = candidates(row, links ++ urls, recorded)

    keyed = for %{id: id} <- KeyMatch.matches(texts(row), candidates), do: id

    for %{id: id, url: url, workspace_id: workspace_id} <- candidates,
        id != row.work_item_id,
        evidence = strongest(url in links or id in recorded, url in urls, id in keyed),
        into: %{},
        do: {id, {evidence, workspace_id}}
  end

  defp strongest(true = _recorded, _address, _key), do: :recorded
  defp strongest(_recorded, true = _address, _key), do: :address
  defp strongest(_recorded, _address, true = _key), do: :key
  defp strongest(_recorded, _address, _key), do: nil

  # The work items that an open record links to the change request's address.
  defp recorded(%ChangeRequest{url: nil}), do: []

  defp recorded(%ChangeRequest{url: url, organisation_id: organisation_id}) do
    Repo.all(
      from f in Fact,
        where: f.kind == "ticket.change_linked" and f.state == :open and f.url == ^url,
        where: f.organisation_id == ^organisation_id,
        where: is_nil(f.change_request_id) and not is_nil(f.work_item_id),
        select: f.work_item_id
    )
  end

  # The candidates that may have evidence: every open one, for its key, and a finished one
  # with one of the addresses or a record.
  defp candidates(row, addresses, recorded) do
    workspace_ids = ChangeRequests.workspaces_of(row)

    Repo.all(
      from w in WorkItem,
        join: i in Item,
        on: i.id == w.item_id and i.organisation_id == w.organisation_id,
        join: n in Node,
        on: n.id == i.adapter_id,
        where: w.organisation_id == ^row.organisation_id and w.workspace_id in ^workspace_ids,
        where: not w.test and w.state != :undone,
        where: w.state == :exploring or i.url in ^addresses or w.id in ^recorded,
        select: %{
          id: w.id,
          workspace_id: w.workspace_id,
          open: w.state == :exploring,
          url: i.url,
          key: i.key,
          keys_unique: n.keys_unique
        }
    )
  end

  # The ids of the work items whose link changed.
  defp write(row, evidence, now) do
    links =
      Repo.all(
        from l in Link,
          join: w in WorkItem,
          on: w.id == l.work_item_id,
          where: l.change_request_id == ^row.id,
          order_by: l.id,
          lock: fragment("FOR UPDATE OF ?", l),
          select: {l, w.state == :exploring}
      )

    changed =
      for {link, open?} <- links,
          action = action(link, evidence[link.work_item_id], open? and row.state == :open),
          action != :keep do
        :ok = apply_action(action, link, now)
        link.work_item_id
      end

    added = Map.drop(evidence, for({link, _open?} <- links, do: link.work_item_id))

    Repo.insert_all(
      Link,
      for {work_item_id, {evidence, workspace_id}} <- added do
        %{
          id: Ecto.UUID.generate(),
          organisation_id: row.organisation_id,
          workspace_id: workspace_id,
          work_item_id: work_item_id,
          change_request_id: row.id,
          evidence: evidence,
          inserted_at: now,
          updated_at: now
        }
      end
    )

    changed ++ Map.keys(added)
  end

  # What becomes of a link whose work item has `evidence` now: the evidence to set on it,
  # `:remove` or `:keep`. `open?` is whether the change request and the work item are open.
  defp action(%Link{removed_at: %DateTime{}}, _evidence, _open?), do: :keep
  defp action(%Link{evidence: :member}, _evidence, _open?), do: :keep
  defp action(%Link{evidence: evidence}, {evidence, _workspace_id}, _open?), do: :keep
  defp action(%Link{}, {evidence, _workspace_id}, _open?), do: evidence
  defp action(%Link{}, nil, true = _open?), do: :remove
  defp action(%Link{}, nil, _open?), do: :keep

  defp apply_action(:remove, %Link{id: id}, _now) do
    Repo.delete_all(from l in Link, where: l.id == ^id)
    :ok
  end

  defp apply_action(evidence, %Link{id: id}, now) do
    Repo.update_all(from(l in Link, where: l.id == ^id),
      set: [evidence: evidence, updated_at: now]
    )

    :ok
  end
end

defmodule Apiary.Stages.AcceptedGate do
  # The gate that its change requests pass: the gate `person` of a stage with
  # `hands_over: true` that is the last stage of its process (`at?/2`). Once at least one
  # change request of the work item counts there and every one that counts is accepted,
  # the gate passes with no person (`Apiary.Stages.pass_when_accepted/1`).
  #
  # `read/3` is the one rule. The pass, the Approve button (`Apiary.Stages.status/4`) and
  # the refusal of an Approve (`Apiary.Stages.approve/4`) all ask it.
  #
  # ## The change requests that count (`counted/1`)
  #
  #   * Those that a run of the current take in sent a version to. Of each artifact, only
  #     the one its newest such version went to in each place (adapter and collection), so
  #     a new one replaces a closed one.
  #   * The one that the work item was taken in from (`source_change_request_id`).
  #
  # A change request that a member or an evidence linked (`Apiary.ChangeRequests.Link`)
  # does not count.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, warn: false

  alias Apiary.{AccessKeys, ChangeRequests, Processes, Repo}
  alias Apiary.Adapters.Connections
  alias Apiary.Artifacts.{Delivery, Version}
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.WorkItems.WorkItem

  @accepted "change.accepted"

  @typedoc """
  Who passes the gate now: `:accepted`, it passes with no person; `:waiting`, a change
  request may still be accepted, so it waits for that; `:person`, a person approves.
  """
  @type passes :: :accepted | :waiting | :person

  @typedoc "A change request that counts, as the gate card shows it."
  @type line :: %{
          id: String.t(),
          ref: String.t() | nil,
          url: String.t(),
          state: :open | :handed_over | :conflicts | :accepted | :closed,
          checks: :failing | :running | nil,
          behind: boolean
        }

  @doc """
  at?/2 is whether the change requests of a work item can pass the gate of `stage`, a
  stage of `document`, a process document or a version: its gate is a person's, and it
  hands the change over (`Apiary.Processes.hands_over?/1`) as the last stage of its process.
  """
  @spec at?(Processes.Version.t() | map | nil, map) :: boolean
  def at?(document, %{"id" => id} = stage) do
    Processes.hands_over?(stage) and get_in(stage, ["gate", "kind"]) != "none" and
      match?(%{"id" => ^id}, last_stage(document, id))
  end

  def at?(_document, _stage), do: false

  defp last_stage(document, stage_id) do
    case Processes.process_of(document, stage_id) do
      %{"stages" => stages} -> List.last(stages)
      nil -> nil
    end
  end

  @doc """
  read/3 is who passes the gate of `stage`, the stage of `version` that `work_item` is in,
  and the change requests that count there, `[]` at any other gate.

  A person passes it where `at?/2` is false, where no change request counts, and where no
  change request that is not accepted can be reported accepted: its adapter reports none
  (`reporting/2`), or its system never had it (`never_sent/1`).
  """
  @spec read(WorkItem.t(), Processes.Version.t(), map) :: {passes, [ChangeRequest.t()]}
  def read(%WorkItem{id: id} = work_item, version, stage) do
    if at?(version, stage), do: read_all([work_item])[id], else: {:person, []}
  end

  @doc """
  read_all/1 is `read/3` of each of `work_items`, work items of one organisation at a gate
  that `at?/2` is true of, by the work item's id: the same few reads for any number.
  """
  @spec read_all([WorkItem.t()]) :: %{Ecto.UUID.t() => {passes, [ChangeRequest.t()]}}
  def read_all([]), do: %{}

  def read_all([%WorkItem{organisation_id: organisation_id} | _rest] = work_items) do
    counted = counted(work_items)
    left = for {_id, rows} <- counted, row <- left(rows), uniq: true, do: row
    reporting = reporting(organisation_id, left)
    never_sent = never_sent(left)

    Map.new(work_items, fn %WorkItem{id: id} ->
      rows = counted[id]
      open? = &(MapSet.member?(reporting, &1.adapter_id) and &1.id not in never_sent)

      passes =
        cond do
          rows == [] -> :person
          left(rows) == [] -> :accepted
          Enum.any?(left(rows), open?) -> :waiting
          true -> :person
        end

      {id, {passes, rows}}
    end)
  end

  defp left(rows), do: Enum.reject(rows, &(&1.state == :accepted))

  @doc """
  groups/2 is each of `rows`, change requests of `work_item`, that has a `url`, as the
  gate card shows it: under its place, as Details groups them
  (`Apiary.ChangeRequests.for_details/1`).
  """
  @spec groups(WorkItem.t(), [ChangeRequest.t()]) ::
          [%{heading: String.t() | nil, lines: [line, ...]}]
  def groups(_work_item, []), do: []

  def groups(%WorkItem{organisation_id: organisation_id}, rows) do
    slots = ChangeRequests.slots(rows)
    sent = Enum.filter(rows, &is_binary(&1.url))

    ChangeRequests.by_place(
      organisation_id,
      sent,
      &Map.merge(slots[&1.id], %{id: &1.public_id, ref: &1.external_ref, url: &1.url})
    )
  end

  # The change requests that count for each of `work_items`, by the work item's id, the
  # newest first, as Details lists them.
  defp counted(work_items) do
    ids = Enum.map(work_items, & &1.id)
    sources = for %{source_change_request_id: id} when is_binary(id) <- work_items, do: id

    sent =
      from c in ChangeRequest,
        join: w in WorkItem,
        on: w.id == c.work_item_id,
        join: v in Version,
        on: v.change_request_id == c.id,
        join: d in DispatchRun,
        on: d.id == v.run_id,
        where: w.id in ^ids and d.work_item_id == w.id and d.take_in == w.take_in,
        distinct: [v.artifact_id, c.adapter_id, c.collection],
        order_by: [asc: v.artifact_id, asc: c.adapter_id, asc: c.collection, desc: v.number],
        select: %{id: c.id}

    rows =
      Repo.all(
        from c in ChangeRequest,
          left_join: s in subquery(from s in subquery(sent), distinct: true, select: %{id: s.id}),
          on: s.id == c.id,
          where: not is_nil(s.id) or c.id in ^sources,
          order_by: [desc: c.opened_at, desc: c.id],
          select: {c, not is_nil(s.id)}
      )

    Map.new(work_items, fn %{id: id, source_change_request_id: source} ->
      {id,
       for({row, sent?} <- rows, (sent? and row.work_item_id == id) or row.id == source, do: row)}
    end)
  end

  # The adapters of `rows` whose events of the kind count for the organisation: in use, with
  # the kind declared, and with a connected connection of the organisation, which is in use,
  # as `Apiary.Facts` asks for each event. No event can say that a change request of any
  # other adapter is accepted.
  defp reporting(organisation_id, rows) do
    ids = for %{adapter_id: id} when is_binary(id) <- rows, uniq: true, do: id

    adapters =
      Repo.all(
        from n in Node,
          where: n.id in ^ids and is_nil(n.deleted_at),
          select: {n.id, n.event_kinds}
      )

    for {id, kinds} <- adapters,
        Enum.any?(kinds, &(&1["kind"] == @accepted)),
        Connections.connected(id, organisation_id) != nil,
        AccessKeys.organisation_in_use?(organisation_id),
        into: MapSet.new(),
        do: id
  end

  # The ids of those of `rows` whose send failed for good, so their system never had them.
  defp never_sent(rows) do
    case for(%{url: nil, external_ref: nil, id: id} <- rows, do: id) do
      [] ->
        []

      ids ->
        now = DateTime.utc_now()

        for {id, versions} <-
              from(v in Version, where: v.change_request_id in ^ids)
              |> Repo.all()
              |> Enum.group_by(& &1.change_request_id),
            Enum.all?(versions, &(Delivery.standing(&1, now) == :not_delivered)),
            do: id
    end
  end
end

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
  change request that is not accepted can be reported accepted (`unreported?/2`).
  """
  @spec read(WorkItem.t(), Processes.Version.t(), map) :: {passes, [ChangeRequest.t()]}
  def read(%WorkItem{} = work_item, version, stage) do
    rows = if at?(version, stage), do: counted(work_item), else: []
    {passes(work_item, rows, Enum.reject(rows, &(&1.state == :accepted))), rows}
  end

  defp passes(_work_item, [], []), do: :person
  defp passes(_work_item, _rows, []), do: :accepted

  defp passes(work_item, _rows, left) do
    reporting = reporting(work_item, left)
    if Enum.all?(left, &unreported?(&1, reporting)), do: :person, else: :waiting
  end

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

  # The newest first, as Details lists them.
  defp counted(%WorkItem{id: id, take_in: take_in} = work_item) do
    sent =
      from c in ChangeRequest,
        join: v in Version,
        on: v.change_request_id == c.id,
        join: d in DispatchRun,
        on: d.id == v.run_id,
        where: c.work_item_id == ^id and d.work_item_id == ^id and d.take_in == ^take_in,
        distinct: [v.artifact_id, c.adapter_id, c.collection],
        order_by: [asc: v.artifact_id, asc: c.adapter_id, asc: c.collection, desc: v.number],
        select: %{id: c.id}

    source = List.wrap(work_item.source_change_request_id)

    Repo.all(
      from c in ChangeRequest,
        where: c.id in subquery(from s in subquery(sent), select: s.id) or c.id in ^source,
        order_by: [desc: c.opened_at, desc: c.id]
    )
  end

  # Whether no event can say that `row` is accepted: its adapter is not among `reporting`
  # (`reporting/1`), or its send failed for good, so its system never had it.
  defp unreported?(row, reporting),
    do: not MapSet.member?(reporting, row.adapter_id) or never_sent?(row)

  # The adapters of `rows` whose events of the kind count for the work item: in use, with
  # the kind declared, and with a connected connection of the work item's organisation,
  # which is in use, as `Apiary.Facts` asks for each event.
  defp reporting(%WorkItem{organisation_id: organisation_id}, rows) do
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

  defp never_sent?(%ChangeRequest{url: nil, external_ref: nil, id: id}) do
    now = DateTime.utc_now()
    versions = Repo.all(from v in Version, where: v.change_request_id == ^id)
    versions != [] and Enum.all?(versions, &(Delivery.standing(&1, now) == :not_delivered))
  end

  defp never_sent?(_row), do: false
end

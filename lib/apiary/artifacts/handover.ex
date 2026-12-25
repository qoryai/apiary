defmodule Apiary.Artifacts.Handover do
  @moduledoc false

  # Whether a work item's change is handed over for people to review, and the entry of a
  # change request written again when that, or the outcome of its verification, changes.
  #
  # A work item is handed over while its stage is at or past the first stage with
  # `hands_over: true` of its process version (`Apiary.Processes.handed_over?/2`). Each
  # `change_request` entry carries the fact as `handed_over` (`Apiary.Artifacts.Delivery`),
  # and the version keeps the number of its newest entry in the adapter's change feed
  # (`delivery_seq`) and the fact that entry carries (`delivery_handed_over`). The entry
  # carries the outcome of the change request's verification too
  # (`Apiary.Artifacts.ChangeOutcome`), and nothing else keeps the outcome last sent: it is
  # read from the entry in the feed, which is never pruned.
  #
  # ## Writing the entry again: `sync/1`
  #
  # Each writer of a work item's `stage_id` calls `sync/1` after the write, in its
  # transaction, with the work item held `FOR UPDATE`: a stage placement (`Apiary.Stages`,
  # which places the work item of a take in again too) and an undo
  # (`Apiary.WorkItems.Moves`). So does a process version made current or a trial dropped,
  # for each open work item (`Apiary.Stages.renew_items/1`). So do an adapter's reply and failure report, once stored
  # (`Apiary.Artifacts.Delivery.delivered/2` and `failed/2`).
  # `Apiary.Processes.rekey_machine/3` does not: it makes a version current that
  # differs from the one before only in a machine type's key, so the mark and the fact stay the
  # same.
  #
  # For each change request of the work item (`Apiary.ChangeRequests`) that is `open`,
  # `sync/1` takes its newest version with an entry (`delivery_seq`). A change request
  # that is `accepted` or `closed` gets no entry, as the contract has it; once it is open
  # again, `Apiary.ChangeRequests.reopen/1` calls `sync/1`, which writes the entry where
  # the fact differs from the value last written. A version with no change request is
  # never written again. An artifact whose newest version is a withdrawal
  # (`Apiary.Artifacts.withdrawn?/1`) is left out. It leaves that version as it is:
  #
  #   * while its entry waits for the adapter's reply or failure report (`delivery`
  #     `sent`): the reply's `sync/1` writes the newest fact then, once, and nothing when
  #     the fact is back to what the entry said, as the contract has it;
  #   * when its entry already says the work item's fact, and the outcome where there is
  #     one: with none, as after a move back that withdrew the approval, the adapter keeps
  #     what it has, so there is nothing to tell. An entry whose adapter is gone counts as
  #     one that says the outcome;
  #   * when it went where the change request is that the work item was taken in from
  #     (`Apiary.Artifacts.Delivery.to_source?/2`);
  #   * when the adapter no longer lists the version's kind in `change_kinds`: the change
  #     stays in Qory Apiary, as for a first entry.
  #
  # Otherwise it reads the entry from the adapter's feed and writes it again, later in the
  # feed: the same members, with `handed_over` the fact, `verification` the outcome where
  # there is one, else as the entry had it, `must_understand`
  # `["/handed_over"]` (`Apiary.Artifacts.ChangeEntry.must_understand/0`), and `previous`
  # the entry's `title` and the newest address that the adapter reported for the change
  # request, from a reply to this version or to another version of its row
  # (`Apiary.Artifacts.Delivery.previous_address/2`). The version is `sent` again, with the
  # new number and fact; its reply stays, and its failure is cleared. The work item's
  # trail gets the entry `change_request.hand_over`, by the instance, where the fact changed.
  #
  # Nothing is written, and the version records a failure, as a first send records one,
  # when:
  #
  #   * the adapter the entry went to is gone (`delivery_adapter_id` nil, as a reply then
  #     finds no version: `Apiary.Artifacts.Delivery.find_sent/3`), or no collection of the
  #     adapter with the version's `delivery_collection_ref` is live, on a connected
  #     connection and assigned to the version's workspace, or that workspace has no
  #     target row with the adapter and that collection ref, as for a first send:
  #     `failed`, `target_removed`;
  #   * the entry fails the contract's check (`Apiary.Artifacts.Delivery.check/1`):
  #     `failed`, `invalid`, with the place that failed.
  #
  # In the update that stores the adapter's failure report for a version
  # (`Apiary.Artifacts.Delivery.failed/2`), a write again of that version that finds the
  # target gone leaves the report, its detail and `delivery_at` as they are. Every other
  # failure replaces the stored one.
  #
  # A failure never raises, so a stage move is never rolled back by it. A failure that
  # Qory Apiary records leaves the fact the entry said, so the next change of the work
  # item's stage or version tries again. A failure that the adapter reports for the entry
  # written again is sent again as `resend/3` has it.
  #
  # ## Sending again: `resend/3`
  #
  # A version whose delivery the adapter reported failed for a reason that the version
  # does not cause, a first entry or one written again, is written again in the same way,
  # with the work item's fact and outcome then, on the adapter's periodic check of its
  # collection, for 24 hours from the first failure
  # (`Apiary.Artifacts.Delivery.resend/2`), with no entry in the trail.
  #
  # A version sent before `delivery_seq` existed has none, and is never written again.
  #
  # The lock order is that of a send: the work item, then the feed's counter row
  # (`Apiary.Adapters.Feed.append/2`). A work item whose change requests go to several
  # adapters takes their counter rows in the order of the adapters' ids, so two syncs
  # never wait for each other's rows.

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Audit, Processes, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Feed
  alias Apiary.Artifacts.{ChangeEntry, ChangeOutcome, Delivery, Version}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.WorkItems.WorkItem

  @doc """
  handed_over?/1 is whether the work item `work_item_id` is handed over for review, read
  from its row: its stage is at or past the first stage with `hands_over: true` of its
  process version (`Apiary.Processes.handed_over?/2`). False for a work item with no
  stage.
  """
  @spec handed_over?(Ecto.UUID.t()) :: boolean
  def handed_over?(work_item_id) when is_binary(work_item_id),
    do: fact(Apiary.Stages.at_row(Repo.get!(WorkItem, work_item_id)))

  @doc """
  handed_over_after_gate?/1 is whether the work item `work_item_id` is handed over once the
  approval at the gate of its stage, already written, takes effect: `handed_over?/1` at
  the stage the approval moves it to, past the stages that the runner passes over at once
  (`Apiary.Stages.rests_after_gate/1`). An approval sends its versions before it moves the
  work item on (`Apiary.Artifacts.Delivery.approved/2`), so their first entries say where
  the approval takes the work item.
  """
  @spec handed_over_after_gate?(Ecto.UUID.t()) :: boolean
  def handed_over_after_gate?(work_item_id) when is_binary(work_item_id) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item_id))

    case Apiary.Stages.rests_after_gate(work_item) do
      nil -> false
      stage_id -> Processes.handed_over?(Processes.version_for(work_item), stage_id)
    end
  end

  @doc """
  sync/2 writes again the entry of each change request of the work item, given or by id,
  whose entry says another `handed_over` than the work item's, or another outcome of its
  verification than the one there is now (the moduledoc). The caller
  holds the work item `FOR UPDATE`, in its transaction. `:ok`, also when nothing is
  written or a failure is recorded.

  With `reported: version_id`, the id of the version whose failure report the caller has
  just stored, a write again of that version that finds the target gone keeps the report.
  """
  @spec sync(WorkItem.t() | Ecto.UUID.t(), keyword) :: :ok
  def sync(work_item, opts \\ [])
  def sync(%WorkItem{id: id}, opts), do: sync(id, opts)

  def sync(work_item_id, opts) when is_binary(work_item_id) do
    case written(work_item_id) do
      [] ->
        :ok

      versions ->
        # The caller may hold a struct from before its write: the place is read from the
        # process row again.
        work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item_id))
        fact = fact(work_item)

        for %Version{delivery: delivery} = version <- versions,
            delivery != :sent,
            not Delivery.to_source?(work_item, target(version)),
            do: sync_version(version, work_item, fact, opts[:reported])

        :ok
    end
  end

  defp sync_version(%Version{delivery_handed_over: said} = version, work_item, fact, reported) do
    outcome = ChangeOutcome.current(work_item, target(version))

    if said != fact or new_outcome?(version, outcome),
      do: write_again(version, work_item, {fact, outcome}, reported, said != fact)
  end

  # Whether there is an outcome and the version's newest entry says another, or none.
  defp new_outcome?(_version, nil), do: false

  defp new_outcome?(version, outcome) do
    case entry(version) do
      nil -> false
      data -> data[Atom.to_string(ChangeOutcome.member())] != outcome
    end
  end

  @doc """
  resend/3 writes again the entry of each change request of the work item
  `work_item_id` whose newest version with an entry went to the adapter `adapter_id` and
  the collection ref `collection`, and is due to be sent again
  (`Apiary.Artifacts.Delivery.resend_due?/2`), with the work item's `handed_over` and
  outcome, as `sync/2` writes an entry again, with no entry in the work item's trail. The
  caller holds the work item `FOR UPDATE`, in its transaction. The number of entries written.
  """
  @spec resend(Ecto.UUID.t(), Ecto.UUID.t(), String.t()) :: non_neg_integer
  def resend(work_item_id, adapter_id, collection) when is_binary(work_item_id) do
    now = DateTime.utc_now()

    case for %Version{delivery_adapter_id: ^adapter_id, delivery_collection_ref: ^collection} =
               version <- written(work_item_id),
             Delivery.resend_due?(version, now),
             do: version do
      [] ->
        0

      versions ->
        work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, work_item_id))
        fact = fact(work_item)

        Enum.count(versions, fn version ->
          not Delivery.to_source?(work_item, target(version)) and
            write_again(
              version,
              work_item,
              {fact, ChangeOutcome.current(work_item, target(version))},
              nil,
              false
            ) == :written
        end)
    end
  end

  # Where the entry of `version` went.
  defp target(version),
    do: %{
      adapter_id: version.delivery_adapter_id,
      collection_external_ref: version.delivery_collection_ref
    }

  defp fact(%WorkItem{stage_id: nil}), do: false

  defp fact(%WorkItem{stage_id: stage_id} = work_item),
    do: Processes.handed_over?(Processes.version_for(work_item), stage_id)

  # The newest version with an entry of each open change request of the work item whose
  # artifact is not withdrawn (`Apiary.Artifacts.withdrawn?/1`); a version with no row is
  # left out. A newer version with no entry, such as one that waits for its gate, leaves
  # the older one as the change request's newest entry.
  # In the order of their adapters' ids, so each sync appends to the feeds' counter rows
  # in one order and two syncs cannot deadlock (the moduledoc).
  defp written(work_item_id) do
    from(v in Version,
      join: a in assoc(v, :artifact),
      as: :artifact,
      join: c in assoc(v, :change_request),
      where: a.work_item_id == ^work_item_id and not is_nil(v.delivery_seq),
      where: c.state == :open,
      where: ^Apiary.Artifacts.not_withdrawn_name(),
      distinct: v.change_request_id,
      order_by: [desc: v.number]
    )
    |> Repo.all()
    |> Enum.sort_by(& &1.delivery_adapter_id)
  end

  # `:written` once the entry is in the feed, with `said`, the fact and the outcome, else
  # `:ok`. With `audit?`, the work item's trail gets the entry `change_request.hand_over`.
  defp write_again(version, work_item, said, reported, audit?) do
    with adapter_id when is_binary(adapter_id) <- version.delivery_adapter_id,
         %Node{kind: :adapter} = adapter <- Repo.get(Node, adapter_id),
         %{} = data <- entry(version) do
      collection = version.delivery_collection_ref

      cond do
        data["change_kind"] not in List.wrap(adapter.change_kinds) ->
          :ok

        not Delivery.reached?(version, adapter.id, collection) or
            not Delivery.target_row?(version, adapter.id, collection) ->
          removed(version, reported)

        true ->
          append(adapter, version, work_item, copy(data, version, said), audit?)
      end
    else
      _gone -> removed(version, reported)
    end
  end

  # `target_removed`, except on the version whose failure report was just stored.
  defp removed(%Version{id: id}, id), do: :ok
  defp removed(version, _reported), do: failed(version, :target_removed, nil)

  # The version's newest entry in the feed of its adapter, its members with string keys; nil
  # once the adapter is gone.
  defp entry(%Version{delivery_adapter_id: nil}), do: nil

  defp entry(%Version{delivery_adapter_id: adapter_id, delivery_seq: seq}) do
    Repo.one(
      from f in "adapter_feed",
        where: f.adapter_id == type(^adapter_id, :binary_id) and f.seq == ^seq,
        where: f.kind == "change_request",
        select: f.data
    )
  end

  # The entry written again: the same members, with `handed_over` the fact, the outcome where
  # there is one, and `previous` the title of the entry it repeats and the change request's
  # newest address, each where there is one.
  defp copy(data, version, {fact, outcome}) do
    previous =
      %{}
      |> put_given("title", data["title"])
      |> put_given("address", address(Delivery.previous_address(version, written_again: true)))

    data
    |> Map.put("kind", "change_request")
    |> Map.put("handed_over", fact)
    |> put_given(Atom.to_string(ChangeOutcome.member()), outcome)
    |> Map.put("must_understand", ChangeEntry.must_understand())
    |> Map.delete("previous")
    |> then(&if(previous == %{}, do: &1, else: Map.put(&1, "previous", previous)))
  end

  defp address(%{} = address) do
    case Map.take(address, ["url", "ref"]) do
      taken when taken == %{} -> nil
      taken -> taken
    end
  end

  defp address(_none), do: nil

  defp put_given(map, _key, nil), do: map
  defp put_given(map, key, value), do: Map.put(map, key, value)

  defp append(adapter, version, work_item, entry, audit?) do
    case Delivery.check(entry) do
      :ok ->
        {:ok, seq} = Feed.append(adapter, Delivery.feed_entry(entry))

        set(version,
          delivery: :sent,
          delivery_seq: seq,
          delivery_handed_over: entry["handed_over"],
          delivery_failure: nil,
          delivery_detail: nil,
          delivery_failed_at: Delivery.first_failed_at(version)
        )

        if audit? do
          {:ok, _entry} =
            Audit.record(Repo, scope(work_item), :"change_request.hand_over", work_item, %{
              details: %{
                "handed_over" => entry["handed_over"],
                "change_request_id" => version.public_id
              }
            })
        end

        :written

      {:error, %{errors: errors}} ->
        failed(version, :invalid, Delivery.detail(errors))
    end
  end

  defp failed(version, reason, detail),
    do: set(version, delivery: :failed, delivery_failure: reason, delivery_detail: detail)

  defp set(%Version{id: id}, set) do
    {1, _rows} =
      Repo.update_all(from(v in Version, where: v.id == ^id),
        set: [delivery_at: DateTime.utc_now()] ++ set
      )

    :ok
  end

  # The instance, acting by itself in the work item's workspace.
  defp scope(%WorkItem{organisation_id: organisation_id, workspace_id: workspace_id}) do
    Scope.for_instance(
      %Organisation{id: organisation_id},
      %Workspace{id: workspace_id, organisation_id: organisation_id}
    )
  end
end

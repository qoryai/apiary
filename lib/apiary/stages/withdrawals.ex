defmodule Apiary.Stages.Withdrawals do
  # The rule for which approvals and confirmations count after a work item goes back to an
  # earlier stage. Every way back writes a `:move` (`Apiary.Stages.GateDecision`) with the
  # stage it lands on, `to_stage_id`: a member's Move, an escalation's Move back, a switch
  # of track, a run's return, a return of Request changes and a take in again.
  #
  # A decision of the work item counts when it was made in the work item's take in and no
  # move of that take in made after it lands on its stage or an earlier one. So a move back
  # to Shape withdraws every approval of Shape and of each later stage, and a later
  # approval counts again. A switch sets the track of the gate before the stage it lands
  # on, so a move withdraws it only when it lands before that stage. Both stages are placed
  # in the process version the move was written under, its `process_version_id`, so two
  # versions that order stages differently are never compared. Stages are compared only
  # within one process of a `qory.process/v2` file: a move in one process withdraws no
  # decision of another. Where the move's version does not have either stage, the place
  # is unknown, and the move withdraws the decision. A move with no `to_stage_id`
  # withdraws nothing.
  #
  # A confirmation of Explore's proposal (`Apiary.WorkItems.Confirmation`) counts when no
  # move of its take in made after it lands on Explore's stage, the stage of the run it
  # confirms, or an earlier one. A run with no stage is Explore's
  # (`Apiary.WorkItems.Explore.at_stage/2`), at the first stage of the process that take in
  # starts (`Apiary.Stages.take_in/3`). The run's stage is placed in the move's version too, and
  # an unknown place withdraws the confirmation, as it withdraws a decision.
  #
  # A withdrawn decision or confirmation stays in its table: nothing deletes or changes it.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.WorkItems.{Confirmation, WorkItem}

  # The SQL of the place of the stage `stage` in the process version `version`: a row of
  # `p`, the place of its process in the file, and `o`, its place in that process, each
  # from 1; no row for a stage the version does not have. A v1 document is one process.
  placed = fn version, stage ->
    "(SELECT pr.p, s.o FROM process_versions AS pv, " <>
      "jsonb_array_elements(COALESCE(pv.document -> 'processes', " <>
      "jsonb_build_array(pv.document))) WITH ORDINALITY AS pr(process, p), " <>
      "jsonb_array_elements(pr.process -> 'stages') WITH ORDINALITY AS s(stage, o) " <>
      "WHERE pv.id = #{version} AND s.stage ->> 'id' = #{stage})"
  end

  # Whether the stage `to` is at or before the stage `stage`, less `less` places, both in
  # the process version `version`: false for stages of two processes, NULL where either
  # place is unknown.
  at_or_before = fn version, to, stage, less ->
    "(SELECT CASE WHEN x.p <> y.p THEN false ELSE x.o <= y.o - #{less} END " <>
      "FROM #{placed.(version, to)} AS x, #{placed.(version, stage)} AS y)"
  end

  # Whether a move to the stage `to` under the process version `version` withdraws a
  # decision with the `escalation_id`, `stage_id` and `to_stage_id` given, each as SQL. A
  # comparison with an unknown place is NULL, which COALESCE turns into a withdrawal.
  withdraws = fn version, to, escalation, stage, to_stage ->
    """
    COALESCE(
      CASE WHEN #{escalation} IS NULL THEN #{at_or_before.(version, to, stage, 0)}
        ELSE #{at_or_before.(version, to, to_stage, 1)} END,
      true
    )
    """
  end

  # The SQL of the id of the first stage of the process that take in starts, in the
  # process version `version`: a v1 document's first stage.
  first_stage = fn version ->
    "(SELECT pr.process -> 'stages' -> 0 ->> 'id' FROM process_versions AS pv, " <>
      "jsonb_array_elements(COALESCE(pv.document -> 'processes', " <>
      "jsonb_build_array(pv.document || '{\"start\": {\"take_in\": true}}'))) " <>
      "WITH ORDINALITY AS pr(process, p) " <>
      "WHERE pv.id = #{version} AND pr.process -> 'start' ->> 'take_in' = 'true' " <>
      "ORDER BY pr.p LIMIT 1)"
  end

  # Whether a move made after the decision withdraws it. The arguments are the decision's
  # work item, take in and time, its `escalation_id`, its `stage_id`, and its
  # `to_stage_id`.
  @withdrawn """
  EXISTS (
    SELECT 1 FROM gate_decisions AS m
    WHERE m.work_item_id = ? AND m.take_in = ? AND m.kind = 'move' AND m.inserted_at > ?
      AND m.to_stage_id IS NOT NULL
      AND #{withdraws.("m.process_version_id", "m.to_stage_id", "?", "?", "?")}
  )
  """

  # Whether a move not written yet withdraws the decision. The arguments are the decision's
  # `escalation_id`; the move's process version and stage, the version and the decision's
  # `stage_id`; and the move's process version and stage, the version and the decision's
  # `to_stage_id`.
  @withdrawn_by """
  #{withdraws.("?", "?", "?", "?", "?")}
  """

  # Whether a move made after the confirmation withdraws it, with the confirmation's
  # columns in place of the marks. A run with no stage is at the first stage of the
  # process that take in starts.
  confirmation = """
  EXISTS (
    SELECT 1 FROM dispatch_runs AS wr
    JOIN gate_decisions AS wm ON wm.work_item_id = wr.work_item_id AND wm.take_in = wr.take_in
    WHERE wr.work_item_id = {work_item_id} AND wr.take_in = {take_in}
      AND wr.attempt = {attempt} AND wm.kind = 'move' AND wm.inserted_at > {confirmed_at}
      AND wm.to_stage_id IS NOT NULL
      AND COALESCE(
        #{at_or_before.("wm.process_version_id", "wm.to_stage_id", "COALESCE(wr.stage_id, #{first_stage.("wm.process_version_id")})", 0)},
        true
      )
  )
  """

  fill = fn columns ->
    Enum.reduce(columns, confirmation, fn {key, value}, sql ->
      String.replace(sql, "{#{key}}", value)
    end)
  end

  @confirmation_withdrawn fill.(
                            work_item_id: "?",
                            take_in: "?",
                            attempt: "?",
                            confirmed_at: "?"
                          )
  @confirmation_withdrawn_c fill.(
                              work_item_id: "c.work_item_id",
                              take_in: "c.take_in",
                              attempt: "c.attempt",
                              confirmed_at: "c.confirmed_at"
                            )

  # counted/2 is `query`, whose gate decisions are bound as `:decision`, with only the
  # decisions of `work_item` that count: made in its take in and withdrawn by no later
  # move. None counts for a work item with no take in.
  @doc false
  @spec counted(Ecto.Queryable.t(), WorkItem.t()) :: Ecto.Query.t()
  def counted(query, %WorkItem{take_in: nil}), do: from(_ in query, where: false)

  def counted(query, %WorkItem{take_in: take_in}) do
    from [decision: d] in query,
      where: d.take_in == ^take_in,
      where:
        not fragment(
          @withdrawn,
          d.work_item_id,
          d.take_in,
          d.inserted_at,
          d.escalation_id,
          d.stage_id,
          d.to_stage_id
        )
  end

  # counted/3 is `counted/2` without the decisions that `moves` would withdraw too: each
  # `{process_version_id, to_stage_id}` of a move that an act would write, for a read of
  # what the act starts (`Apiary.Stages.starts_in/4`).
  @doc false
  @spec counted(Ecto.Queryable.t(), WorkItem.t(), [{Ecto.UUID.t(), String.t()}]) ::
          Ecto.Query.t()
  def counted(query, work_item, moves) do
    Enum.reduce(moves, counted(query, work_item), fn {version_id, to}, query ->
      from [decision: d] in query,
        where:
          not fragment(
            @withdrawn_by,
            d.escalation_id,
            type(^version_id, Ecto.UUID),
            ^to,
            type(^version_id, Ecto.UUID),
            d.stage_id,
            type(^version_id, Ecto.UUID),
            ^to,
            type(^version_id, Ecto.UUID),
            d.to_stage_id
          )
    end)
  end

  # confirmations/0 is the query of the confirmations that count, bound as
  # `:confirmation`.
  @doc false
  @spec confirmations() :: Ecto.Query.t()
  def confirmations do
    from c in Confirmation,
      as: :confirmation,
      where:
        not fragment(
          @confirmation_withdrawn,
          c.work_item_id,
          c.take_in,
          c.attempt,
          c.confirmed_at
        )
  end

  # confirmation_withdrawn_sql/0 is the rule of `confirmations/0` as SQL text, for a query
  # written as SQL text with the confirmation as `c`: true where a move withdraws it.
  @doc false
  @spec confirmation_withdrawn_sql() :: String.t()
  def confirmation_withdrawn_sql, do: @confirmation_withdrawn_c
end

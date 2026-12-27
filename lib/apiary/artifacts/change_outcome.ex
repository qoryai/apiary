defmodule Apiary.Artifacts.ChangeOutcome do
  # The outcome of a change request's verification, the member `verification` of its
  # `change_request` entry in an adapter's change feed (`changes.schema.json`,
  # `$defs.change_request`). The member's name and its fields are only here.
  #
  #   * `version`: the version of the target that was checked, `target_version` of the
  #     verification;
  #   * `url`: the work item's permanent address (`Apiary.WorkItems.stable_url/1`);
  #   * `criteria`: each row of the matrix, in its order, but those of a removed
  #     criterion: `text` from the version of the acceptance criteria that the
  #     verification names (`criteria_version`), whatever version is the newest; `state`,
  #     `met` or `not_met`, where a row for a person to judge is `met` once a member's
  #     approval covers the verification; and `proof`, at most one link, to the row on the
  #     page of the stage that made the verification, with the target's public id where the
  #     work item has several targets. Its kind is `film` where a proof file
  #     of the row (`Apiary.Artifacts.Verification.with_proof/4`) is a film, else `picture`
  #     where one is a picture, else `record` for another file. A row with no file has no
  #     link, `[]`, whatever its evidence line says;
  #   * `look_at`: one line with the names of the sensitive areas, where the change
  #     touches any, then the lines of the verification's `look_at` (`look_at/1`). The
  #     gate card shows the same lines before the approval.
  #
  # ## Which verification
  #
  # `current/2` takes the newest version of the verification `main` that counts, that a
  # run of the work item's take in wrote in the change request's target, and that an
  # approval covers. The approvals are those that count (`Apiary.Stages.Withdrawals`), so
  # after a move back to an earlier stage there is no outcome until the next approval.
  #
  # The runs of every target write versions of the one verification `main`, and an
  # approval lists only the highest-numbered. The gate passes the stage for all targets at
  # once, so an approval that lists version `n` covers each target's newest version up to
  # `n` made at the same stage. A later version is not approved.
  #
  # An entry that fails the contract's check is not sent, and an outcome never keeps a
  # change request back: one that does not fit is none.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Artifacts, Repo}
  alias Apiary.Adapters.ChangeRequest
  alias Apiary.Artifacts.{Verification, Version}
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.Target
  alias Apiary.Stages.{GateDecision, Withdrawals}
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @member :verification
  @members ~w(version url criteria look_at)
  @criterion_members ~w(text state proof)
  @proof_members ~w(url kind)

  # The most lines the member takes from the verification's `look_at`.
  @max_look_at 5
  # The most characters of a line, by the contract, counted as code points.
  @max_line 2_000

  @doc "member/0 is the name of the member of a `change_request` entry."
  @spec member() :: atom
  def member, do: @member

  @doc """
  closed?/1 is whether `outcome`, where it is an object, has only members that the contract
  defines, in its criteria and their proof too. Anything else is left to the contract's
  check (`Apiary.Adapters.ChangeRequest.validate/1`).
  """
  @spec closed?(term) :: boolean
  def closed?(outcome) do
    criteria = objects(outcome, "criteria")

    only?([outcome], @members) and only?(criteria, @criterion_members) and
      only?(Enum.flat_map(criteria, &objects(&1, "proof")), @proof_members)
  end

  defp objects(%{} = object, name), do: List.wrap(object[name])
  defp objects(_value, _name), do: []

  defp only?(values, members),
    do: Enum.all?(values, &(not is_map(&1) or Map.keys(&1) -- members == []))

  @doc """
  current/2 is the outcome, a map with string keys as the entry has it, of the change
  request of `work_item` at `target`, its `adapter_id` and `collection_external_ref` (the
  moduledoc). Nil where the target has no approved verification, where the verification
  has no criterion to list, where a document cannot be read, and where the outcome does
  not fit the contract's entry.
  """
  @spec current(WorkItem.t(), map) :: map | nil
  def current(%WorkItem{} = work_item, %{adapter_id: adapter_id} = target)
      when is_binary(adapter_id) do
    with [_ | _] = approvals <- approvals(work_item),
         %Target{} = target <- target(work_item, target),
         artifacts = written_in(Artifacts.list(work_item), work_item.take_in, target.id),
         {%Version{} = version, approvals} <- approved(artifacts, approvals),
         %{} = document <- Apiary.Stages.Artifacts.read_json(version),
         %{commit: commit} = verification when is_binary(commit) <-
           Verification.verification(document),
         %{} = criteria <- criteria(work_item, document["criteria_version"]),
         verification =
           Verification.with_proof(verification, artifacts, work_item.take_in, version.number),
         [_ | _] = listed <- listed(verification.rows, criteria) do
      page = page(work_item, version)
      query = target_query(work_item, target)
      judged? = Enum.any?(approvals, &(not &1.automatic))

      outcome = %{
        "version" => commit,
        "url" => Apiary.WorkItems.stable_url(work_item),
        "criteria" =>
          for {row, text} <- listed do
            %{
              "text" => text,
              "state" => state(row.state, judged?),
              "proof" => proof(row, page, query)
            }
          end,
        "look_at" => look_at(document)
      }

      if ChangeRequest.verification?(outcome), do: outcome
    else
      _none -> nil
    end
  end

  def current(%WorkItem{}, _target), do: nil

  # The approvals that count and list a version of the verification `main`: that version's
  # number and stage, and whether no member gave the approval.
  defp approvals(%WorkItem{id: id} = work_item) do
    from(d in GateDecision,
      as: :decision,
      join: v in Version,
      on: fragment("? @> to_jsonb(?::text)", d.versions, v.public_id),
      join: a in assoc(v, :artifact),
      where: d.work_item_id == ^id and d.kind == :approve,
      where: a.work_item_id == ^id and a.type == "verification" and a.name == "main",
      select: %{number: v.number, stage_id: v.stage_id, automatic: d.automatic}
    )
    |> Withdrawals.counted(work_item)
    |> Repo.all()
  end

  # The workspace's row of `target`, whose id its runs have.
  defp target(%WorkItem{workspace_id: workspace_id}, target),
    do: Repo.one(Target.by_key(workspace_id, target), log: false)

  # `artifacts` with only the versions that a run of the take in wrote in the target, so
  # the proof is the target's too: two targets' films have the same names.
  defp written_in(artifacts, take_in, target_id) do
    for artifact <- Artifacts.of_take_in(artifacts, take_in),
        do: %{
          artifact
          | versions: Enum.filter(artifact.versions, &(&1.run.target_id == target_id))
        }
  end

  # The newest version of the verification that counts and is approved, with the approvals
  # that cover it.
  defp approved(artifacts, approvals) do
    Enum.find_value(verifications(artifacts), fn version ->
      covering =
        Enum.filter(
          approvals,
          &(&1.stage_id == version.stage_id and &1.number >= version.number)
        )

      covering != [] && {version, covering}
    end)
  end

  @doc """
  to_approve/3 is the versions of the verification `main` that an approval at the stage
  `stage_id` would cover, of `artifacts` (`Apiary.Artifacts.list/1`): for each target, the
  newest that counts and that a run of the take in `take_in` wrote there. So the page
  that asks for the approval has the lines (`look_at/1`) that the outcome then has. A
  verification with no criteria has no outcome (`current/2`): its lines are on the page
  alone.
  """
  @spec to_approve([map], String.t(), integer | nil) :: [map]
  def to_approve(artifacts, stage_id, take_in) do
    artifacts
    |> Artifacts.of_take_in(take_in)
    |> verifications()
    |> Enum.filter(&(&1.stage_id == stage_id))
    |> Enum.uniq_by(& &1.run.target_id)
  end

  # The versions of the verification `main` that count, newest first.
  defp verifications(artifacts) do
    for %{type: "verification", name: "main"} = artifact <- artifacts,
        not Artifacts.withdrawn?(artifact),
        version <- artifact.versions,
        not version.withdrawn and not Artifacts.cancelled?(version),
        do: version
  end

  defp criteria(work_item, number) when is_integer(number) do
    with %Version{} = version <-
           Artifacts.numbered(work_item, "acceptance-criteria", "main", number),
         do: version |> Apiary.Stages.Artifacts.read_json() |> Verification.criteria()
  end

  defp criteria(_work_item, _none), do: nil

  # Each row with its criterion's text, without those of a removed criterion. Nil where a
  # row's criterion is not in `criteria`: the outcome would leave out a result.
  defp listed(rows, %{criteria: criteria}) do
    found = for row <- rows, do: {row, Enum.find(criteria, &(&1.id == row.criterion))}

    if Enum.all?(found, &elem(&1, 1)),
      do: for({row, %{removed: nil, text: text}} <- found, do: {row, text})
  end

  defp state(:met, _judged?), do: "met"
  defp state(:person, true), do: "met"
  defp state(_state, _judged?), do: "not_met"

  # The page of a work item with several targets has a list for each, with the same
  # criteria: the address names the target.
  defp target_query(work_item, target) do
    case WorkItemTarget.targets(work_item) do
      [_one, _another | _rest] -> [target: target.public_id]
      _one -> []
    end
  end

  # The criterion is in the query, which sign-in keeps; it drops a fragment.
  defp proof(row, page, query) do
    case kind(row) do
      nil ->
        []

      kind ->
        query = URI.encode_query([criterion: row.criterion] ++ query)
        [%{"url" => "#{page}?#{query}", "kind" => kind}]
    end
  end

  defp kind(%{proof: files}) do
    kinds = Enum.map(files, & &1.kind)

    cond do
      :film in kinds -> "film"
      :picture in kinds -> "picture"
      files != [] -> "record"
      true -> nil
    end
  end

  # The address of the tab of the stage that made `version`
  # (`ApiaryWeb.WorkItemLive.Show`).
  defp page(%WorkItem{} = work_item, %Version{stage_id: stage_id}) do
    {organisation, workspace} =
      Repo.one!(
        from w in Workspace,
          join: o in Organisation,
          on: o.id == w.organisation_id,
          where: w.id == ^work_item.workspace_id,
          select: {o.slug, w.slug}
      )

    "#{Apiary.Setup.public_url()}/#{organisation}/#{workspace}/work/#{work_item.number}/stages/#{stage_id}"
  end

  @doc """
  look_at/1 is what a person looks at before an approval, of the verification `document`,
  decoded: one line with the names of the sensitive areas, where the change touches any,
  then the lines of the document's `look_at`, at most #{@max_look_at}. Each is plain text
  that a run wrote. [] for none, and for a value of another shape. The areas line is cut
  to the contract's #{@max_line} characters.
  """
  @spec look_at(term) :: [String.t()]
  def look_at(document) do
    case Verification.verification(document) do
      %{areas: areas} -> areas_line(areas) ++ lines(document["look_at"])
      nil -> []
    end
  end

  defp areas_line([]), do: []

  defp areas_line(areas) do
    line = gettext("Sensitive areas: %{names}", names: Enum.join(areas, ", "))
    [line |> String.codepoints() |> Enum.take(@max_line) |> Enum.join()]
  end

  defp lines(lines) when is_list(lines),
    do: lines |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.take(@max_look_at)

  defp lines(_none), do: []
end

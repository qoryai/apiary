defmodule Apiary.ChangeRequests.Links do
  # A member's acts on the links of a work item to change requests
  # (`Apiary.ChangeRequests.Link`): a link by the change request's address, and the removal
  # of a link. A member's act wins over the evidence: `Apiary.ChangeRequests.Matching`
  # keeps a link that a member made, and one that a member removed stays removed until a
  # member links the change request again.
  #
  # Each act asks `Apiary.Access` for `work_item.link_change` of the work item, which is
  # live and no test, and writes an entry of that action, about the work item, with the
  # change request's public id and whether it was linked. Once the act commits, the
  # workspaces are told (`Apiary.ChangeRequests.broadcast/2`).
  #
  # An act locks the work item `FOR UPDATE`, then the change request, then the link, the
  # order of `Apiary.ChangeRequests`.
  @moduledoc false

  import Ecto.Query, only: [from: 2, lock: 2]

  alias Apiary.{Access, Adapters, Audit, ChangeRequests, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.PublicId
  alias Apiary.WorkItems.{State, WorkItem}

  @action :"work_item.link_change"

  @typedoc """
  Why an act changes nothing: the work item is not in the scope's workspace or is a test
  (`:not_found`) or not live (`:not_live`), `Apiary.Access` refuses the person, or the
  act's answer.
  """
  @type refusal :: :not_found | :not_live | Access.reason()

  @doc """
  link_by_address/3 links `work_item` to the change request whose address is `address`,
  less the white space around it, character for character, as `link_by_member/3` does;
  `{:error, :not_held}` where the workspace's collections
  (`Apiary.ChangeRequests.collections_of/1`) have none. Where several have the address, it
  is the one opened last.
  """
  @spec link_by_address(Scope.t(), WorkItem.t(), String.t()) ::
          {:ok, Link.t()} | {:error, :not_held | :already_linked | refusal}
  def link_by_address(%Scope{} = scope, %WorkItem{} = work_item, address)
      when is_binary(address) do
    address = String.trim(address)

    act(scope, work_item, true, fn held ->
      # Postgres takes no NUL in a text.
      if not String.contains?(address, "\0") do
        Repo.one(
          from c in ChangeRequests.in_workspace_query(held.workspace_id),
            where: c.url == ^address,
            order_by: [desc: c.opened_at, desc: c.id],
            limit: 1
        )
      end
    end)
  end

  @doc """
  link_by_member/3 links `work_item` to `change_request`: a new link, or the link that a
  member removed, with the evidence `:member` and the person who links it. Refused are a
  change request that the work item is linked to, by a link or by the run that opened it
  (`:already_linked`), and one of a collection that the workspace does not have, or that is
  gone (`:not_held`).
  """
  @spec link_by_member(Scope.t(), WorkItem.t(), ChangeRequest.t()) ::
          {:ok, Link.t()} | {:error, :not_held | :already_linked | refusal}
  def link_by_member(%Scope{} = scope, %WorkItem{} = work_item, %ChangeRequest{} = row),
    do: act(scope, work_item, true, fn _held -> row end)

  @doc """
  remove_link/3 removes the link of `work_item` to `change_request`, or to the change
  request with that public id. The link's row stays, with who removed it and when.
  `{:error, :not_linked}` for one that the work item has no link to, and for the one that a
  run of the work item opened.
  """
  @spec remove_link(Scope.t(), WorkItem.t(), ChangeRequest.t() | String.t()) ::
          {:ok, Link.t()} | {:error, :not_linked | refusal}
  def remove_link(scope, work_item, %ChangeRequest{public_id: id}),
    do: remove_link(scope, work_item, id)

  def remove_link(%Scope{} = scope, %WorkItem{} = work_item, id) when is_binary(id) do
    act(scope, work_item, false, fn held ->
      if PublicId.valid?(ChangeRequest.prefix(), id) do
        Repo.get_by(ChangeRequest, public_id: id, organisation_id: held.organisation_id)
      end
    end)
  end

  @doc """
  collection_nouns/1 is what the sources of the collections that the workspace
  `workspace_id` has (`Apiary.ChangeRequests.collections_of/1`) call their collections, one
  for each source (`Apiary.Adapters.collection_noun/1`).
  """
  @spec collection_nouns(Ecto.UUID.t()) :: [%{one: String.t(), other: String.t()} | nil]
  def collection_nouns(workspace_id) when is_binary(workspace_id) do
    ids = workspace_id |> ChangeRequests.collections_of() |> Enum.map(& &1.adapter_id)

    from(n in Node, where: n.id in ^ids, order_by: [n.inserted_at, n.id])
    |> Repo.all()
    |> Enum.map(&Adapters.collection_noun/1)
  end

  @doc """
  linkable?/1 is whether a change request with an address is held of a collection that the
  workspace `workspace_id` has (`Apiary.ChangeRequests.collections_of/1`), so that a member
  may link one.
  """
  @spec linkable?(Ecto.UUID.t()) :: boolean
  def linkable?(workspace_id) when is_binary(workspace_id) do
    Repo.exists?(
      from c in ChangeRequests.in_workspace_query(workspace_id), where: not is_nil(c.url)
    )
  end

  # Links the work item to the change request that `find` gives for the work item held, or
  # with `link?` false removes the link, in a transaction, then tells the workspaces.
  defp act(scope, work_item, link?, find) do
    result =
      Repo.transact(fn ->
        with {:ok, held} <- hold(scope, work_item),
             row = hold_row(find.(held), held, link?),
             {:ok, link} <- write(link?, scope, held, row),
             {:ok, _entry} <-
               Audit.record(Repo, scope, @action, held, %{
                 details: %{"change_request_id" => row.public_id, "linked" => link?}
               }) do
          {:ok, {link, row}}
        end
      end)

    with {:ok, {%Link{} = link, row}} <- result do
      :ok = ChangeRequests.broadcast([row], [link.work_item_id])
      {:ok, link}
    end
  end

  # The work item of the scope's workspace, asked the action of, then held `FOR UPDATE`,
  # read again and asked again, as `Apiary.WorkItems.Moves` holds one.
  defp hold(
         %Scope{
           organisation: %Organisation{id: organisation_id},
           workspace: %Workspace{id: workspace_id, organisation_id: organisation_id},
           user: %{id: user_id}
         } = scope,
         %WorkItem{id: id}
       )
       when is_binary(user_id) do
    query =
      from w in WorkItem,
        where: w.id == ^id and w.organisation_id == ^organisation_id,
        where: w.workspace_id == ^workspace_id and not w.test

    with %WorkItem{} = found <- Repo.one(query),
         :ok <- Access.authorize(scope, @action, found),
         %WorkItem{} = held <- query |> lock("FOR UPDATE") |> Repo.one(),
         :ok <- Access.authorize(scope, @action, held) do
      if State.live?(held.state), do: {:ok, held}, else: {:error, :not_live}
    else
      nil -> {:error, :not_found}
      {:error, _reason} = refused -> refused
    end
  end

  defp hold(%Scope{}, %WorkItem{}), do: {:error, :not_found}

  # The change request as it is now, held `FOR UPDATE`; nil for none, one that is gone, and,
  # to link, one of a collection that the workspace does not have.
  defp hold_row(nil, _held, _link?), do: nil

  defp hold_row(%ChangeRequest{id: id}, held, link?) do
    rows = if link?, do: ChangeRequests.in_workspace_query(held.workspace_id), else: ChangeRequest
    Repo.one(from c in rows, where: c.id == ^id, lock: fragment("FOR UPDATE OF ?", c))
  end

  defp write(true = _link?, _scope, _held, nil), do: {:error, :not_held}
  defp write(false = _link?, _scope, _held, nil), do: {:error, :not_linked}

  # The change request that a run of the work item opened, and the one that it was taken in
  # from.
  defp write(true, _scope, %{id: id}, %{work_item_id: id}), do: {:error, :already_linked}
  defp write(false, _scope, %{id: id}, %{work_item_id: id}), do: {:error, :not_linked}

  defp write(true, _scope, %{source_change_request_id: id}, %{id: id}),
    do: {:error, :already_linked}

  defp write(false, _scope, %{source_change_request_id: id}, %{id: id}),
    do: {:error, :not_linked}

  defp write(link?, scope, held, row) do
    link =
      Repo.one(
        from l in Link,
          where: l.work_item_id == ^held.id and l.change_request_id == ^row.id,
          lock: "FOR UPDATE"
      )

    case {link?, link} do
      {true, nil} ->
        Repo.insert(%Link{
          organisation_id: held.organisation_id,
          workspace_id: held.workspace_id,
          work_item_id: held.id,
          change_request_id: row.id,
          evidence: :member,
          added_by_id: scope.user.id
        })

      {true, %Link{removed_at: nil}} ->
        {:error, :already_linked}

      {true, %Link{}} ->
        link
        |> Ecto.Changeset.change(
          evidence: :member,
          added_by_id: scope.user.id,
          removed_at: nil,
          removed_by_id: nil
        )
        |> Repo.update()

      {false, %Link{removed_at: nil}} ->
        link
        |> Ecto.Changeset.change(
          removed_at: DateTime.utc_now(),
          removed_by_id: scope.user.id
        )
        |> Repo.update()

      {false, _none_or_removed} ->
        {:error, :not_linked}
    end
  end
end

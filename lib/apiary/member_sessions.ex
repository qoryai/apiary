defmodule Apiary.MemberSessions do
  @moduledoc false

  # The work items that members have in a program on their computer, with the feature
  # `workflow_model`, as the member contract has them (qoryai/integrations,
  # `contracts/member/v1`): `take/3` finds the work item that a person named and gives it
  # to them, `hand_back/2` takes one back, and `decide/3` does what they decide about one
  # (`Apiary.Dispatches.MemberRun`).
  #
  # A person names a work item by the number that it has in its workspace. It is looked for
  # in every workspace they reach, or in the one they named, among the work items they may
  # read there. Where several workspaces have it, the ones with a target at the address the
  # person works at are meant; else the person must name one.
  #
  # Or by a ticket of the Backlogs of those workspaces, its key or its address at its
  # source. Where the key is several tickets', the ones whose target is the address the
  # person works at are meant; else the person must send an address. The ticket's work item
  # is taken, or the ticket is taken in first (`Apiary.Dispatches.MemberRun.take_in/4`).

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Access, Repo, WorkItems}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.MemberRun
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.Target
  alias Apiary.Sources.{Backlog, Item}
  alias Apiary.WorkItems.WorkItem

  @typedoc """
  What a person asks: the work item, the workspace they named, as `<organisation>/<workspace>`,
  the address they work at, and the program they work in.
  """
  @type asked :: %{
          work_item: {:number, pos_integer} | {:ticket, String.t()},
          workspace: String.t() | nil,
          address: %{system: String.t(), path: String.t()} | nil,
          runtime: String.t(),
          cancel_run: Ecto.UUID.t() | nil
        }

  @typedoc "What `Apiary.Dispatches.MemberRun.take/4` gave, with the work item's workspace."
  @type taken :: %{
          scope: Scope.t(),
          work_item: WorkItem.t(),
          run: Apiary.Runs.Run.t() | nil,
          waits_for: atom
        }

  @doc false
  # take/3 gives the work item that `asked` names to the person of `scope`, whose request
  # `access_key` signed. `scope` has the person alone, with no organisation.
  @spec take(Scope.t(), AccessKey.t(), asked) ::
          {:ok, taken}
          | {:error,
             MemberRun.refusal()
             | {:run_active, Ecto.UUID.t(), workspace :: String.t()}
             | {:cannot_take_in, atom}
             | {:several_workspaces, [String.t(), ...]}
             | {:several_tickets, [String.t(), ...]}}
  def take(%Scope{} = scope, %AccessKey{} = access_key, asked) do
    scopes = reached(scope, asked.workspace)
    how = Map.take(asked, [:runtime, :address, :cancel_run])

    with {:ok, found, there} <- find(scopes, asked),
         {:ok, taken} <- there |> taken(found, access_key, how) |> placed(there) do
      {:ok, Map.put(taken, :scope, there)}
    else
      # Another request took the ticket in between the two reads: its work item is there.
      {:error, {:taken_in, _work_item}} -> take(scope, access_key, asked)
      {:error, _refusal} = refused -> refused
    end
  end

  # The person need not have named the workspace of the work item that a machine works on.
  defp placed({:error, {:run_active, run_id}}, there),
    do: {:error, {:run_active, run_id, workspace(there)}}

  defp placed(answer, _there), do: answer

  defp taken(there, %WorkItem{} = work_item, access_key, how),
    do: MemberRun.take(there, work_item, access_key, how)

  defp taken(there, %Item{} = item, access_key, how),
    do: MemberRun.take_in(there, item, access_key, how)

  @doc false
  # hand_back/2 takes the work item `public_id` back from the person of `scope`
  # (`Apiary.Dispatches.MemberRun.hand_back/2`), in any workspace they reach.
  @spec hand_back(Scope.t(), term) ::
          :ok | {:error, :not_found | {:work_item_taken, WorkItem.t()}}
  def hand_back(%Scope{} = scope, public_id) do
    case WorkItems.locate(scope, public_id) do
      {:ok, work_item, there} -> MemberRun.hand_back(there, work_item)
      :error -> {:error, :not_found}
    end
  end

  @doc false
  # decide/3 is `act` on the work item `public_id`, in any workspace that the person of
  # `scope` reaches, with the scope of its workspace, and with the function that holds the
  # work item for the change (`Apiary.Dispatches.MemberRun.decide/4`).
  @spec decide(Scope.t(), term, (Scope.t(), WorkItem.t(), hold -> answer)) :: answer
        when hold: ((-> :ok), (WorkItem.t() -> {:ok, term} | {:error, term}) -> answer),
             answer: :ok | {:error, term}
  def decide(%Scope{} = scope, public_id, act) do
    case WorkItems.locate(scope, public_id) do
      {:ok, work_item, there} ->
        act.(there, work_item, &MemberRun.decide(there, work_item, &1, &2))

      :error ->
        {:error, :not_found}
    end
  end

  @doc false
  # readable/2 is the work item `public_id`, in any workspace that the person of `scope`
  # reaches, where they may read it, for a read of its files.
  @spec readable(Scope.t(), term) :: {:ok, WorkItem.t()} | {:error, :not_found}
  def readable(%Scope{} = scope, public_id) do
    case WorkItems.locate(scope, public_id) do
      {:ok, work_item, _there} -> {:ok, work_item}
      :error -> {:error, :not_found}
    end
  end

  @doc false
  # The workspace of `scope` as the member contract writes it.
  @spec workspace(Scope.t()) :: String.t()
  def workspace(%Scope{
        organisation: %Organisation{slug: organisation},
        workspace: %Workspace{slug: workspace}
      }),
      do: organisation <> "/" <> workspace

  # The person's scope in each workspace they reach, or in the one named `name` alone.
  defp reached(scope, name) do
    scopes = WorkItems.person_scopes(scope)
    if name, do: Map.filter(scopes, fn {_id, there} -> workspace(there) == name end), else: scopes
  end

  defp find(scopes, %{work_item: {:number, number}} = asked) do
    workspace_ids = Map.keys(scopes)

    found =
      for work_item <-
            Repo.all(
              from w in WorkItem,
                where: w.number == ^number and w.workspace_id in ^workspace_ids
            ),
          there = scopes[work_item.workspace_id],
          work_item = %{work_item | workspace: there.workspace},
          Access.can?(there, :"work_item.read", work_item),
          do: {work_item, there}

    case at_address(found, asked.address) do
      [] -> {:error, :not_found}
      [{work_item, there}] -> {:ok, work_item, there}
      several -> {:error, {:several_workspaces, several |> Enum.map(&named/1) |> Enum.sort()}}
    end
  end

  # A ticket with a work item is that work item, in the workspace it is in, where the person
  # reaches it there; a ticket with none is of the workspace whose Backlog it is in.
  defp find(scopes, %{work_item: {:ticket, text}} = asked) do
    found =
      for {_workspace_id, there} <- scopes,
          {item, work_item} <- Backlog.named(there, text),
          do: {item, work_item, there}

    case found |> at_target(asked.address) |> Enum.uniq_by(fn {item, _, _} -> item.url end) do
      [] ->
        {:error, :not_found}

      [{%Item{url: url}, _, _}] ->
        of_ticket(scopes, Enum.filter(found, &(elem(&1, 0).url == url)), asked)

      several ->
        {:error, {:several_tickets, several |> Enum.map(&elem(&1, 0).url) |> Enum.sort()}}
    end
  end

  # One ticket, in the Backlog of each of `found`, one or more.
  defp of_ticket(scopes, found, asked) do
    places =
      found
      |> Enum.map(fn
        {item, nil, there} ->
          {item, there}

        {_item, %WorkItem{workspace_id: id} = work_item, _there} ->
          there = scopes[id]
          readable? = there != nil and Access.can?(there, :"work_item.read", work_item)
          if readable?, do: {%{work_item | workspace: there.workspace}, there}, else: :elsewhere
      end)
      |> Enum.reject(&(&1 == :elsewhere))
      # One of a workspace, a work item before a ticket that two of its integrations list.
      |> Enum.sort_by(&is_struct(elem(&1, 0), Item))
      |> Enum.uniq_by(fn {_found, there} -> there.workspace.id end)

    case at_address(places, asked.address) do
      [{found, there}] -> {:ok, found, there}
      [] -> {:error, {:cannot_take_in, :taken}}
      several -> {:error, {:several_workspaces, several |> Enum.map(&named/1) |> Enum.sort()}}
    end
  end

  # Of several found tickets, those whose target has the address, where one does.
  defp at_target([_one, _another | _rest] = found, %{system: system, path: path}) do
    case Enum.filter(found, fn {item, _, _} ->
           {item.target_system, item.target_path} == {system, path}
         end) do
      [] -> found
      fitting -> fitting
    end
  end

  defp at_target(found, _address), do: found

  defp named({_found, there}), do: workspace(there)

  # Of several found work items, those of the workspaces with a target at `address`, where
  # one has it.
  defp at_address([_one, _another | _rest] = found, %{system: system, path: path}) do
    ids = for {_found, there} <- found, do: there.workspace.id

    with_target =
      Repo.all(
        from t in Target,
          where: t.workspace_id in ^ids and t.system == ^system and t.path == ^path,
          select: t.workspace_id
      )

    case Enum.filter(found, fn {_found, there} -> there.workspace.id in with_target end) do
      [] -> found
      fitting -> fitting
    end
  end

  defp at_address(found, _address), do: found
end

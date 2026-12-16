defmodule Apiary.WorkItems.Group do
  # A group: a work item that groups other work items of its workspace, such as a release,
  # a campaign or a batch of cases. One row per grouped work item, `member_id`, with its
  # group, `group_id`, and when a member linked it, `linked_at`; a work item is in one
  # group at most. A work item becomes a group when a member adds its first work item
  # (`add/3`). A group is a work item like any other: it has its own place and runs its
  # processes, and a group run that writes also writes the place of each work item it
  # groups (`Apiary.Dispatches.WritableChanges.grouped/1`).
  #
  # Adding a work item asks `Apiary.Access` for `work_item.link_change` of the group.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query, only: [from: 2, lock: 2]

  alias Apiary.{Access, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.WorkItems.WorkItem

  @typedoc "A grouped work item's link to its group."
  @type t :: %__MODULE__{}

  @typedoc "A work item as the Details of a group show it."
  @type line :: %{number: pos_integer, title: String.t()}

  @action :"work_item.link_change"

  @primary_key false
  @foreign_key_type :binary_id
  schema "work_item_links" do
    belongs_to :member, WorkItem, primary_key: true
    belongs_to :group, WorkItem
    field :linked_at, :utc_datetime_usec
  end

  @doc false
  # The group of `work_item`, nil where it is in none.
  @spec group_of(WorkItem.t()) :: line | nil
  def group_of(%WorkItem{id: id}) do
    Repo.one(
      from l in __MODULE__,
        join: g in WorkItem,
        on: g.id == l.group_id,
        where: l.member_id == ^id,
        select: %{number: g.number, title: g.title}
    )
  end

  @doc false
  # The work items that `work_item` groups, by number; none where it is no group.
  @spec members(WorkItem.t()) :: [line]
  def members(%WorkItem{id: id}) do
    Repo.all(
      from l in __MODULE__,
        join: m in WorkItem,
        on: m.id == l.member_id,
        where: l.group_id == ^id,
        order_by: m.number,
        select: %{number: m.number, title: m.title}
    )
  end

  @doc false
  # The live work items that the work item `group_id` groups, by number.
  @spec grouped(Ecto.UUID.t()) :: [WorkItem.t()]
  def grouped(group_id) do
    Repo.all(
      from m in WorkItem,
        join: l in __MODULE__,
        on: l.member_id == m.id,
        where: l.group_id == ^group_id and m.state == :exploring,
        order_by: m.number
    )
  end

  @doc false
  # The work items that can be added to `group`, by number: the live work items of its
  # workspace other than itself that are in no group and group none.
  @spec candidates(WorkItem.t()) :: [line]
  def candidates(%WorkItem{} = group),
    do: Repo.all(from m in candidates_query(group), select: %{number: m.number, title: m.title})

  defp candidates_query(%WorkItem{id: id, workspace_id: workspace_id}) do
    from m in WorkItem,
      left_join: l in __MODULE__,
      on: l.member_id == m.id,
      where: m.workspace_id == ^workspace_id and m.id != ^id,
      where: m.state == :exploring and is_nil(l.member_id),
      where: m.id not in subquery(from g in __MODULE__, select: g.group_id),
      order_by: m.number
  end

  @doc false
  # Adds the work item numbered `number` to `group`, a live work item of the scope's
  # workspace that is in no group: `{:ok, link}`, or `{:error, :not_found}` where `number` is
  # no candidate (`candidates/1`) or the group is not live or is in a group itself.
  @spec add(Scope.t(), WorkItem.t(), integer) :: {:ok, t} | {:error, :not_found | Access.reason()}
  def add(%Scope{workspace: %{id: workspace_id}} = scope, %WorkItem{id: id}, number)
      when is_integer(number) do
    Repo.transact(fn ->
      query =
        from w in WorkItem,
          left_join: l in __MODULE__,
          on: l.member_id == w.id,
          where: w.id == ^id and w.workspace_id == ^workspace_id,
          where: w.state == :exploring and is_nil(l.member_id)

      with %WorkItem{} = group <- query |> lock("FOR UPDATE OF w0") |> Repo.one(),
           :ok <- Access.authorize(scope, @action, group),
           %WorkItem{} = member <-
             Repo.one(from m in candidates_query(group), where: m.number == ^number) do
        Repo.insert(
          %__MODULE__{member_id: member.id, group_id: group.id, linked_at: DateTime.utc_now()},
          on_conflict: :nothing,
          conflict_target: :member_id
        )
      else
        nil -> {:error, :not_found}
        {:error, _reason} = refused -> refused
      end
    end)
  end
end

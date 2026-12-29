defmodule Apiary.Facts.MemberStart do
  # A member's start of a process of a `qory.process/v2` file on a work item, from the
  # work item's "..." menu (`Apiary.Stages.member_start/4`): a record
  # (`Apiary.Facts.Fact`) of kind `member.start` on the work item alone, keyed by the
  # entry's id, with the member (`acted_by_id`) and the time of the click (`reported_at`).
  # No adapter reports this kind (`Apiary.Facts.report/2` refuses it).
  #
  # A start of a process by the result of another process's run (`then` of a
  # `qory.process/v2` file, `Apiary.Stages`) is a record of kind `process.start` alike,
  # keyed by the process's id, with that run and process as `started_by`, and no member.
  #
  # The record is open until a session of its entry that started after it ends
  # (`session_ended/4`): handled where the session ended `passed` or `changes-requested`,
  # else closed with no retry. It closes too where the work item's newest run stops, a
  # member cancels a run of the work item, or the work item ends (`close/3`). The answer
  # order reads it as a fact of that entry alone (`Apiary.Facts.Reader`). A start of an
  # entry whose record is open is refused (`open/4`); a later start opens the record
  # again.
  @moduledoc false

  import Ecto.Query

  alias Apiary.Facts.Fact
  alias Apiary.Repo
  alias Apiary.WorkItems.WorkItem

  @kind "member.start"
  @process "process.start"

  @doc "The kind of the record."
  @spec kind() :: String.t()
  def kind, do: @kind

  @doc "The kinds of the records of a start: a member's, and another process's result's."
  @spec kinds() :: [String.t()]
  def kinds, do: [@kind, @process]

  @doc """
  Opens the record of the entry `entry_id` on `work_item` for the member `user_id` at
  `at`, inside the caller's transaction, which holds the work item: a new record, or the
  closed one opened again. `{:error, :already_started}` while it is open.
  """
  @spec open(WorkItem.t(), String.t(), Ecto.UUID.t(), DateTime.t()) ::
          :ok | {:error, :already_started}
  def open(%WorkItem{} = work_item, entry_id, user_id, at) when is_binary(entry_id) do
    case Repo.one(
           from f in of(work_item.id, @kind), where: f.key == ^entry_id, lock: "FOR UPDATE"
         ) do
      %Fact{state: :open, handled_at: nil} ->
        {:error, :already_started}

      %Fact{id: id} ->
        {1, _rows} =
          Repo.update_all(from(f in Fact, where: f.id == ^id),
            set: [
              state: :open,
              handled_at: nil,
              acted_by_id: user_id,
              reported_at: at,
              updated_at: at
            ]
          )

        :ok

      nil ->
        Repo.insert!(%Fact{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          kind: @kind,
          key: entry_id,
          state: :open,
          summary: "",
          reported_at: at,
          acted_by_id: user_id,
          inserted_at: at,
          updated_at: at
        })

        :ok
    end
  end

  @doc """
  Opens the record of the start of the process `entry_id` on `work_item` by the result of
  `started_by`, `%{"run" => run_id, "process" => id}`, at `at`, as `open/4` does, inside
  the caller's transaction, which holds the work item. `:ok` while it is open already.
  """
  @spec open_process(WorkItem.t(), String.t(), map, DateTime.t()) :: :ok
  def open_process(%WorkItem{} = work_item, entry_id, %{} = started_by, at)
      when is_binary(entry_id) do
    found =
      Repo.one(
        from f in of(work_item.id, @process), where: f.key == ^entry_id, lock: "FOR UPDATE"
      )

    case found do
      %Fact{state: :open, handled_at: nil} ->
        :ok

      %Fact{id: id} ->
        {1, _rows} =
          Repo.update_all(from(f in Fact, where: f.id == ^id),
            set: [
              state: :open,
              handled_at: nil,
              started_by: started_by,
              reported_at: at,
              updated_at: at
            ]
          )

        :ok

      nil ->
        Repo.insert!(%Fact{
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          kind: @process,
          key: entry_id,
          state: :open,
          summary: "",
          reported_at: at,
          started_by: started_by,
          inserted_at: at,
          updated_at: at
        })

        :ok
    end
  end

  @doc """
  Whether the work item `work_item_id` has an open start of the process `entry_id` that a
  process's result or a conflict made (`open_process/4`).
  """
  @spec process_open?(Ecto.UUID.t() | nil, String.t()) :: boolean
  def process_open?(nil, _entry_id), do: false

  def process_open?(work_item_id, entry_id),
    do:
      Repo.exists?(
        from f in of(work_item_id, @process),
          where: f.key == ^entry_id and f.state == :open and is_nil(f.handled_at)
      )

  @doc "The ids of the entries with an open record on the work item `work_item_id`."
  @spec open_entries(Ecto.UUID.t() | nil) :: [String.t()]
  def open_entries(nil), do: []

  def open_entries(work_item_id),
    do: Repo.all(from f in open(work_item_id), order_by: [asc: f.reported_at], select: f.key)

  @doc "Each open record of the work item `work_item_id`, as its entry id and when it opened."
  @spec opened(Ecto.UUID.t()) :: %{String.t() => DateTime.t()}
  def opened(work_item_id),
    do:
      Map.new(
        Repo.all(
          from f in open(work_item_id), where: f.kind == @kind, select: {f.key, f.updated_at}
        )
      )

  @doc """
  The condition on a `work_item_facts` row of an open record of the work item
  `work_item_id`, for `Apiary.Facts.Reader` to read with the other records.
  """
  @spec open_of(Ecto.UUID.t()) :: Ecto.Query.dynamic_expr()
  def open_of(work_item_id) do
    dynamic(
      [f],
      f.work_item_id == ^work_item_id and is_nil(f.change_request_id) and
        f.kind in ^kinds() and f.state == :open and is_nil(f.handled_at)
    )
  end

  @doc """
  Closes the record of the entry `entry_id` on `work_item` at the end of a session of the
  entry that started at `started_at`, where the record was open then: handled where
  `handled?`, else closed alone.
  """
  @spec session_ended(WorkItem.t(), String.t(), DateTime.t(), boolean) :: :ok
  def session_ended(%WorkItem{id: id}, entry_id, started_at, handled?) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(f in open(id), where: f.key == ^entry_id and f.updated_at <= ^started_at),
      set: [state: :cleared, handled_at: if(handled?, do: now), updated_at: now]
    )

    :ok
  end

  @doc """
  Closes every open record of the work items `work_item_ids`, at `at`: where the newest
  run stopped, a member cancelled a run, or the work item ended. With `since`, only those
  opened after it.
  """
  @spec close([Ecto.UUID.t()], DateTime.t(), DateTime.t() | nil) :: :ok
  def close(work_item_ids, at, since \\ nil) when is_list(work_item_ids) do
    opened = if since, do: dynamic([f], f.updated_at > ^since), else: true

    Repo.update_all(
      from(f in Fact,
        where: ^opened,
        where: f.work_item_id in ^work_item_ids and is_nil(f.change_request_id),
        where: f.kind in ^kinds() and f.state == :open and is_nil(f.handled_at)
      ),
      set: [state: :cleared, updated_at: at]
    )

    :ok
  end

  @doc """
  When a member last started an entry on `work_item`, open or closed; nil for never.
  """
  @spec acted_at(WorkItem.t()) :: DateTime.t() | nil
  def acted_at(%WorkItem{id: id}),
    do: Repo.one(from f in of(id, @kind), select: max(f.reported_at))

  defp of(work_item_id, kind),
    do:
      from(f in Fact,
        where: f.work_item_id == ^work_item_id and is_nil(f.change_request_id),
        where: f.kind == ^kind
      )

  # The open records of both kinds.
  defp open(work_item_id),
    do:
      from(f in Fact,
        where: f.work_item_id == ^work_item_id and is_nil(f.change_request_id),
        where: f.kind in ^kinds() and f.state == :open and is_nil(f.handled_at)
      )
end

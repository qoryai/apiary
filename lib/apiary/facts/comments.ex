defmodule Apiary.Facts.Comments do
  # The comments from outside on a work item's change requests: the open
  # `change.review_commented` records (`Apiary.Facts.Fact`) of the change requests whose
  # records start the work item's runs (`Apiary.Facts.Reader.owned/1`). A comment starts
  # nothing until a member clicks Run another round on it (`Apiary.Stages.comment_round/4`),
  # which marks the record with the member and the time (`mark/2`), and the run the
  # comment went to (`went_to/2`).
  #
  # An open comment that no member acted on is unread (`unread/2`): the next run that reads
  # feedback reads it with its notes, and the record then keeps that run and the time
  # (`read_by/3`), with no member. No approval closes it. It is read only as long as the
  # versions of that run count (`Apiary.Runs.Run.versions_not_counted?/1`), the feedback it
  # sorted among them: once a member cancelled the run or its push failed, the comment is
  # unread again.
  #
  # A marked open record is a note of kind `:comment` (`notes/1`): feedback that the next
  # run reads, with the comment's text and its author's name in the other system, read
  # from the record, never copied. A cleared record is no note and keeps its mark; one that
  # opens again loses the mark (`Apiary.Facts`), so a member acts on it again.
  #
  # The comments on a change request that no run opened and that is linked to a work item
  # (`Apiary.ChangeRequests.Link`) show in its Thread too. A member's Start a run on one
  # (`Apiary.Stages.named_round/4`) marks it for that work item (`held_linked/2`), and
  # only the run that names that change request for that work item reads it
  # (`named_notes/2`). A change request linked to two work items has one mark: a click on
  # one work item is the click of both. A mark with no run waits for the run of the work
  # item that went on at the click to end (`waiting/1`); one on a work item that ended
  # since counts as no mark.
  @moduledoc false

  import Ecto.Query

  alias Apiary.Adapters
  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.{Fact, Reader}
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Repo
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @kind "change.review_commented"

  @doc """
  The open comment `id` of `work_item`, locked `FOR UPDATE` for a member's act; the caller
  holds the work item first, as `Apiary.Facts.report/2` does. Refused: `:not_found` for
  an id that is no open comment of the work item, `:already_acted` for one that a member
  already acted on from this work item (`marked_here?/2`) or that a run read
  (`read_by/3`), and `:blank` for a comment with no text, which a run would read as
  nothing.
  """
  @spec held(WorkItem.t(), term) ::
          {:ok, Fact.t()} | {:error, :not_found | :already_acted | :blank}
  def held(%WorkItem{} = work_item, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <-
           Repo.exists?(
             from f in Fact,
               join: c in subquery(Reader.owned(work_item)),
               on: c.id == f.change_request_id,
               where: f.id == ^id and f.kind == @kind
           ),
         %Fact{state: :open} = fact <-
           Repo.one(from f in Fact, where: f.id == ^id, lock: "FOR UPDATE") do
      cond do
        marked_here?(fact, work_item) or read?(fact) -> {:error, :already_acted}
        String.trim(fact.comment_text || "") == "" -> {:error, :blank}
        true -> {:ok, fact}
      end
    else
      _none -> {:error, :not_found}
    end
  end

  @doc """
  The open comment `id` on a change request linked to `work_item`, with that change
  request, `{:ok, fact, change_request}`, the record locked `FOR UPDATE` for a member's
  Start a run; the caller holds the work item first. The change request is one that no run
  opened, with a link to the work item that no member removed, and not the one the work
  item was taken in from: its comments are `held/2`'s. Refused: `:not_found` for any
  other id; `:other_work_item` for a change request that a run of another work item
  opened or that another work item was taken in from, whose runs its records start;
  `:already_acted` for a comment that a member acted on, from this work item or another,
  unless the start of that act waits for a work item that ended since; and `:blank` for a
  comment with no text. With `:waiting`, for the start that waits (`waiting/1`), the
  comment is the one whose start waits for this work item, and any other mark refuses it.
  """
  @spec held_linked(WorkItem.t(), term, :click | :waiting) ::
          {:ok, Fact.t(), ChangeRequest.t()}
          | {:error, :not_found | :other_work_item | :already_acted | :blank}
  def held_linked(%WorkItem{} = work_item, id, mode \\ :click) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %ChangeRequest{} = row <-
           Repo.one(
             from f in Fact,
               join: r in ChangeRequest,
               on: r.id == f.change_request_id,
               where: r.id in subquery(from c in linked_rows(work_item), select: c.id),
               where: f.id == ^id and f.kind == @kind,
               select: r
           ),
         %Fact{state: :open} = fact <-
           Repo.one(from f in Fact, where: f.id == ^id, lock: "FOR UPDATE") do
      cond do
        other_work_item?(row) -> {:error, :other_work_item}
        acted?(fact, work_item, mode) -> {:error, :already_acted}
        String.trim(fact.comment_text || "") == "" -> {:error, :blank}
        true -> {:ok, fact, row}
      end
    else
      _none -> {:error, :not_found}
    end
  end

  # Whether a run of another work item than the one it is linked to opened the change
  # request `row`, or another work item was taken in from it: that work item's runs start
  # for its records.
  defp other_work_item?(%ChangeRequest{origin: :run}), do: true

  defp other_work_item?(%ChangeRequest{id: id}),
    do: Repo.exists?(from w in WorkItem, where: w.source_change_request_id == ^id)

  # Whether a member acted on the comment `fact`, of a change request that no work item
  # was taken in from and no run opened: marked, but for a mark with no run whose work
  # item is gone or ended, as its start never comes.
  defp acted?(%Fact{} = fact, %WorkItem{id: id}, :waiting),
    do:
      not (fact.acted_work_item_id == id and is_nil(fact.acted_dispatch_run_id) and acted?(fact))

  defp acted?(%Fact{} = fact, _work_item, :click), do: acted?(fact)

  @doc false
  # acted?/1 is whether a member acted on the comment `fact` (the moduledoc).
  @spec acted?(Fact.t()) :: boolean
  def acted?(%Fact{acted_at: nil}), do: false

  def acted?(%Fact{acted_dispatch_run_id: nil, acted_work_item_id: id}),
    do:
      is_binary(id) and
        Repo.exists?(from w in WorkItem, where: w.id == ^id and w.state == :exploring)

  def acted?(%Fact{}), do: true

  # The change requests linked to `work_item` by a link that no member removed, but those
  # that a run of it opened and the one it was taken in from (`of/1`).
  defp linked_rows(%WorkItem{id: id, organisation_id: organisation_id} = work_item) do
    links =
      from l in Link,
        where: l.work_item_id == ^id and is_nil(l.removed_at),
        select: l.change_request_id

    from c in not_owned(work_item),
      where: c.organisation_id == ^organisation_id and c.id in subquery(links)
  end

  defp not_owned(%WorkItem{id: id, source_change_request_id: source}) do
    query = from c in ChangeRequest, where: not (c.origin == :run and c.work_item_id == ^id)
    if source, do: from(c in query, where: c.id != ^source), else: query
  end

  @doc """
  The comments of `work_item` whose Start a run waits for a run of it to end, oldest
  first, for a caller that holds the work item: marked from this work item, with no run,
  on a change request that no run opened and that it was not taken in from.
  """
  @spec waiting(WorkItem.t()) :: [Fact.t()]
  def waiting(%WorkItem{id: id} = work_item) do
    Repo.all(
      from f in Fact,
        join: r in ChangeRequest,
        on: r.id == f.change_request_id,
        where: r.origin == :seen,
        where: r.id in subquery(from c in not_owned(work_item), select: c.id),
        where: f.kind == @kind and f.acted_work_item_id == ^id,
        where: not is_nil(f.acted_at) and is_nil(f.acted_dispatch_run_id),
        order_by: [asc: f.acted_at, asc: f.id],
        select: f
    )
  end

  @doc """
  Takes the mark off the comment `fact` whose Start a run waits for `work_item`, so a
  member may act on it again. A mark with a run, or from another work item, stays.
  """
  @spec unmark(Fact.t(), WorkItem.t()) :: :ok
  def unmark(%Fact{id: id}, %WorkItem{id: work_item_id}) do
    Repo.update_all(
      from(f in Fact,
        where: f.id == ^id and f.acted_work_item_id == ^work_item_id,
        where: is_nil(f.acted_dispatch_run_id)
      ),
      set: [
        acted_by_id: nil,
        acted_at: nil,
        acted_work_item_id: nil,
        updated_at: DateTime.utc_now()
      ]
    )

    :ok
  end

  @doc """
  Keeps the run `dispatch_run` of `work_item` on each comment of `facts` whose Start a run
  waits for that work item (`waiting/1`): they go with that run, which reads them all
  (`named_notes/2`), and start no other. The caller chose them: those of the change
  request the run names whose clickers may still act.
  """
  @spec went_with(WorkItem.t(), [Fact.t()], DispatchRun.t()) :: :ok
  def went_with(%WorkItem{id: id}, facts, %DispatchRun{} = run) do
    Repo.update_all(
      from(f in Fact,
        where: f.id in ^Enum.map(facts, & &1.id) and f.kind == @kind,
        where: f.acted_work_item_id == ^id and not is_nil(f.acted_at),
        where: is_nil(f.acted_dispatch_run_id)
      ),
      set: [acted_dispatch_run_id: run.id]
    )

    :ok
  end

  @doc """
  Moves the comments that a member started the run `ended` with to `next`, the run queued
  in its place (`Apiary.Dispatches.requeue_for_image/1` and `requeue_for_hand_back/1`, and
  `Apiary.Facts.Starter.taken_over/1`). A comment that `ended` read with no act of a
  member stays with it (`read_by/3`).
  """
  @spec go_on(DispatchRun.t(), DispatchRun.t()) :: :ok
  def go_on(%DispatchRun{id: ended_id}, %DispatchRun{id: next_id}) do
    Repo.update_all(
      from(f in Fact,
        where: f.kind == @kind and f.acted_dispatch_run_id == ^ended_id,
        where: not is_nil(f.acted_at)
      ),
      set: [acted_dispatch_run_id: next_id]
    )

    :ok
  end

  @doc """
  Makes the comments of `work_item` that a member started the run `ended` with on a change
  request linked to it wait for a run again (`waiting/1`): no run was queued in its place.
  """
  @spec wait_again(WorkItem.t(), DispatchRun.t()) :: :ok
  def wait_again(%WorkItem{id: id} = work_item, %DispatchRun{id: ended_id}) do
    linked = from c in not_owned(work_item), where: c.origin == :seen, select: c.id

    Repo.update_all(
      from(f in Fact,
        where: f.kind == @kind and f.acted_dispatch_run_id == ^ended_id,
        where: f.acted_work_item_id == ^id and not is_nil(f.acted_at),
        where: f.change_request_id in subquery(linked)
      ),
      set: [acted_dispatch_run_id: nil]
    )

    :ok
  end

  @doc """
  Takes off the comments of the change request `id` every mark whose Start a run waits,
  as the change request folds into another (`Apiary.ChangeRequests`): its comments are
  then that one's, and no run names it.
  """
  @spec unmark_waiting(Ecto.UUID.t()) :: :ok
  def unmark_waiting(id) do
    Repo.update_all(
      from(f in Fact,
        where: f.change_request_id == ^id and f.kind == @kind,
        where: not is_nil(f.acted_work_item_id) and is_nil(f.acted_dispatch_run_id)
      ),
      set: [acted_by_id: nil, acted_at: nil, acted_work_item_id: nil]
    )

    :ok
  end

  @doc """
  The comments that the run `dispatch_run` of `work_item` reads, besides `notes/1`, as
  notes of the same form: of the change request a member named for it, the open comments
  that a member started that run with, from this work item (`went_with/3`), while that
  change request is open. A run that names none reads those that went with it, of an
  open change request that a run did not open, but the one the work item was taken in
  from: a Start a run that joined the run of its process's row (`Apiary.Stages`).
  `inserted_at` is the time the run was queued, or the click on a comment that joined the
  run later (`Apiary.Stages`), so a session of another run before it, or of the run
  before the click, handled none of them. None for a run that names none, or names the change request the
  work item was taken in from, whose comments are `notes/1`'s.
  """
  @spec named_notes(WorkItem.t(), DispatchRun.t() | nil) :: [map]
  def named_notes(
        %WorkItem{id: id, source_change_request_id: source},
        %DispatchRun{named_change_request_id: named} = run
      )
      when named != source or is_nil(named) do
    of_change_request =
      cond do
        is_binary(named) -> dynamic([f, c], c.id == ^named)
        is_binary(source) -> dynamic([f, c], c.origin == :seen and c.id != ^source)
        true -> dynamic([f, c], c.origin == :seen)
      end

    Repo.all(
      from f in Fact,
        join: c in ChangeRequest,
        on: c.id == f.change_request_id,
        where: ^of_change_request,
        where: c.state == :open,
        where: f.kind == @kind and f.state == :open and f.acted_work_item_id == ^id,
        where: not is_nil(f.acted_at) and f.acted_dispatch_run_id == ^run.id,
        order_by: [asc: f.acted_at, asc: f.id],
        select: %{
          id: nil,
          kind: :comment,
          stage_id: nil,
          user_id: nil,
          author: f.comment_author_name,
          acted_by_id: f.acted_by_id,
          note: f.comment_text,
          artifact_version_id: nil,
          at: f.inserted_at,
          inserted_at:
            type(
              fragment(
                "GREATEST(?, ?)",
                type(^run.inserted_at, :utc_datetime_usec),
                f.acted_at
              ),
              :utc_datetime_usec
            )
        }
    )
  end

  def named_notes(%WorkItem{}, _run), do: []

  @doc """
  Marks the comment `fact` with the member `user_id`, the time `at`, and the work item
  `work_item_id` on whose page the member acted.
  """
  @spec mark(Fact.t(), Ecto.UUID.t() | nil, DateTime.t(), Ecto.UUID.t()) :: :ok
  def mark(%Fact{id: id}, user_id, at, work_item_id) do
    {1, _rows} =
      Repo.update_all(from(f in Fact, where: f.id == ^id),
        set: [
          acted_by_id: user_id,
          acted_at: at,
          acted_work_item_id: work_item_id,
          acted_dispatch_run_id: nil,
          updated_at: at
        ]
      )

    :ok
  end

  @doc """
  The comments of `work_item` that a member acted on, from this work item, and that are
  still open, as notes, oldest first: kind `:comment`, `author` the name of the comment's author in the other
  system, `note` its text, `acted_by_id` the member, `inserted_at` when the member acted,
  and `at` when Qory Apiary stored the comment, the time a run reads, which a member's act
  does not change. They have no `id`, no stage and no person.
  """
  @spec notes(WorkItem.t()) :: [map]
  def notes(%WorkItem{} = work_item) do
    Repo.all(
      from f in Fact,
        join: c in subquery(Reader.owned(work_item)),
        on: c.id == f.change_request_id,
        where: f.kind == @kind and f.state == :open and not is_nil(f.acted_at),
        where: ^here(work_item),
        order_by: [asc: f.acted_at, asc: f.id],
        select: %{
          id: nil,
          kind: :comment,
          stage_id: nil,
          user_id: nil,
          author: f.comment_author_name,
          acted_by_id: f.acted_by_id,
          note: f.comment_text,
          artifact_version_id: nil,
          at: f.inserted_at,
          inserted_at: f.acted_at
        }
    )
  end

  @doc """
  The unread comments of `work_item`, oldest first: open, with a text, that no member
  acted on and no run read (`read_by/3`), each a note as `notes/1` has it, with `fact_id`,
  no `acted_by_id`, and `inserted_at` when Qory Apiary stored it. For a work item with
  several targets, `run` reads those on the change requests of its target, and those of
  none of the work item's targets. A run that names a change request linked to the work
  item reads none (`named_notes/2`).
  """
  @spec unread(WorkItem.t(), DispatchRun.t() | nil) :: [map]
  def unread(%WorkItem{} = work_item, run \\ nil) do
    rows =
      Repo.all(
        from f in Fact,
          as: :fact,
          join: c in subquery(Reader.owned(work_item)),
          on: c.id == f.change_request_id,
          where: f.kind == @kind and f.state == :open,
          where: is_nil(f.acted_at),
          where: is_nil(f.handled_at) or exists(not_counted()),
          where: not is_nil(f.comment_text),
          order_by: [asc: f.inserted_at, asc: f.id],
          select:
            {c.id,
             %{
               fact_id: f.id,
               id: nil,
               kind: :comment,
               stage_id: nil,
               user_id: nil,
               author: f.comment_author_name,
               acted_by_id: nil,
               note: f.comment_text,
               artifact_version_id: nil,
               at: f.inserted_at,
               inserted_at: f.inserted_at
             }}
      )

    rows = Enum.reject(rows, fn {_id, note} -> String.trim(note.note) == "" end)
    ids = rows |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> read_in(work_item, run)
    for {id, note} <- rows, id in ids, do: note
  end

  # Those of the change requests `ids` whose comments `run` reads (`unread/2`).
  defp read_in([], _work_item, _run), do: []

  defp read_in(_ids, %WorkItem{source_change_request_id: source}, %DispatchRun{
         named_change_request_id: named
       })
       when is_binary(named) and named != source,
       do: []

  defp read_in(ids, work_item, %DispatchRun{target_id: target_id}) when is_binary(target_id) do
    case WorkItemTarget.run_targets(work_item) do
      [_first, _second | _more] = targets ->
        others = List.delete(targets, target_id)
        Enum.reject(ids, &(Apiary.Stages.change_request_target(work_item, &1) in others))

      _one ->
        ids
    end
  end

  defp read_in(ids, _work_item, _run), do: ids

  @doc """
  Keeps `run` on each unread comment of `work_item` that it read (`unread/2`): those stored
  by `at`, when its session started. No later run reads them.
  """
  @spec read_by(WorkItem.t(), DispatchRun.t(), DateTime.t()) :: :ok
  def read_by(%WorkItem{} = work_item, %DispatchRun{} = run, %DateTime{} = at) do
    ids =
      for note <- unread(work_item, run),
          not DateTime.after?(note.inserted_at, at),
          do: note.fact_id

    if ids != [] do
      now = DateTime.utc_now()

      Repo.update_all(from(f in Fact, where: f.id in ^ids),
        set: [handled_at: now, acted_dispatch_run_id: run.id, updated_at: now]
      )
    end

    :ok
  end

  @doc """
  The ids of the open comments of `work_item`, acted on or not, that `run` reads where it
  reads feedback, as `unread/2` tells the targets apart, and that were stored by `at`,
  when its session started.
  """
  @spec stored_by(WorkItem.t(), DispatchRun.t(), DateTime.t()) :: [Ecto.UUID.t()]
  def stored_by(%WorkItem{} = work_item, %DispatchRun{} = run, %DateTime{} = at) do
    rows =
      Repo.all(
        from f in Fact,
          join: c in subquery(Reader.owned(work_item)),
          on: c.id == f.change_request_id,
          where: f.kind == @kind and f.state == :open and f.inserted_at <= ^at,
          select: {c.id, f.id}
      )

    ids = rows |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> read_in(work_item, run)
    for {id, fact_id} <- rows, id in ids, do: fact_id
  end

  @doc """
  When Qory Apiary stored the comment that `work_item` was taken in with, the `at` of
  `notes/1`, so its note keeps the time once a member acts on it; the time of the comment
  where its record is gone.
  """
  @spec source_stored_at(WorkItem.t()) :: DateTime.t() | nil
  def source_stored_at(%WorkItem{source_change_request_id: id, source_comment_at: at} = w) do
    Repo.one(
      from f in Fact,
        where: f.change_request_id == ^id and f.kind == @kind,
        where: f.reported_at == ^at and f.comment_text == ^w.source_comment,
        limit: 1,
        select: f.inserted_at
    ) || at
  end

  # Whether a run read the comment `fact` with no act of a member (`read_by/3`), and still
  # counts (`not_counted/0`). The comment that a work item was taken in with has
  # `handled_at` and no run.
  defp read?(%Fact{id: id, acted_at: nil, handled_at: %DateTime{}, acted_dispatch_run_id: run_id})
       when is_binary(run_id),
       do:
         Repo.exists?(from f in Fact, as: :fact, where: f.id == ^id and not exists(not_counted()))

  defp read?(%Fact{}), do: false

  # Whether the run that read the comment `fact` with no act of a member counts no more.
  defp lost?(%Fact{acted_dispatch_run_id: id} = fact), do: is_binary(id) and not read?(fact)

  # The run on the comment `fact` where the versions it wrote count for nothing
  # (`Apiary.Runs.Run.versions_not_counted?/1`), its sorted feedback among them: a comment
  # that it read with no act of a member is then unread again.
  defp not_counted, do: Run.not_counted_dispatch_run(:fact, :acted_dispatch_run_id)

  @doc """
  When a member last acted, from `work_item`, on a comment of its change requests: those
  a run of it opened and the one it was taken in from, open or ended, the comment open or
  cleared; nil for never. A comment that opened again since has no mark.
  """
  @spec acted_at(WorkItem.t()) :: DateTime.t() | nil
  def acted_at(%WorkItem{} = work_item),
    do: Repo.one(from [f, _c] in of(work_item), where: ^here(work_item), select: max(f.acted_at))

  # A mark counts on `work_item` where a member acted from it, or where the record keeps no
  # work item, as an act before Qory Apiary kept one did. A mark from another work item, on
  # a change request that was linked to it and is now this one's, counts as none here.
  defp here(%WorkItem{id: id}),
    do: dynamic([f], is_nil(f.acted_work_item_id) or f.acted_work_item_id == ^id)

  defp marked_here?(%Fact{acted_at: nil}, _work_item), do: false

  defp marked_here?(%Fact{acted_work_item_id: id}, %WorkItem{id: work_item_id}),
    do: is_nil(id) or id == work_item_id

  @doc """
  The comments of `work_item`'s change requests, as `acted_at/1` finds them, for its
  Thread, oldest first. Each is a map: `id`; `at`, the time of the comment; `author`,
  `text` and `url`, as the adapter sent them; `integration`, the name of the integration
  that sent it, else of its change request's, nil for none; `open`, whether a member may
  still act on it (`held/2`, but for its text); `acted_by_id` and `acted_at`; and `went`,
  where the note of the act went (`went/2`), nil before an act and for an act from another
  work item, which counts as none here; `unread`, whether the next run that reads feedback
  reads it (`unread/2`); `reading`, the number of the run whose session reads it now with
  no act (`Apiary.Stages.reading_comments/1`), nil for none; `read_in`, the number of the run that read it with no act
  (`read_by/3`), nil for none; `change` and `named` nil.

  The comments of the change requests linked to it are among them (`linked/1`), each with
  `change`, its change request: `row`, the `ChangeRequest`; `line`, as
  `Apiary.ChangeRequests.for_details/1` has it; `noun`; `collection`, the name of its
  collection; and `other`, whether another work item's runs start for it
  (`held_linked/2`). For them `went` is nil and `named` is the click: nil before one, or
  for one that counts as none; `{:started, dispatch_run, number}`, with the run it queued
  and its number; or `{:waiting, work_item, wait}`, for a start that waits on that work
  item, with what it waits for (`Apiary.Stages.named_wait/1`). `here` is whether the
  click was on this work item.
  `acted_by_id` and `acted_at` are nil where `named` is.
  """
  @spec thread(WorkItem.t()) :: [map]
  def thread(%WorkItem{} = work_item) do
    reading = Apiary.Stages.reading_comments(work_item)

    from([f, c] in of(work_item),
      left_join: n in Node,
      on: n.id == f.adapter_id,
      left_join: m in Node,
      on: m.id == c.adapter_id,
      order_by: [asc: f.reported_at, asc: f.id],
      select: %{
        fact: f,
        integration: coalesce(coalesce(n.title, n.name), coalesce(m.title, m.name)),
        open: f.state == :open and c.state == :open
      }
    )
    |> Repo.all()
    |> Enum.map(fn %{fact: fact} = row ->
      here? = marked_here?(fact, work_item)

      %{
        id: fact.id,
        at: fact.reported_at,
        author: fact.comment_author_name,
        text: fact.comment_text,
        url: fact.comment_url,
        integration: row.integration,
        open: row.open,
        acted_by_id: if(here?, do: fact.acted_by_id),
        acted_at: if(here?, do: fact.acted_at),
        went: if(here?, do: went(work_item, fact)),
        went_stage: if(here?, do: went_stage(work_item, fact)),
        unread: row.open and is_nil(fact.acted_at) and (is_nil(fact.handled_at) or lost?(fact)),
        reading: if(row.open, do: reading[fact.id]),
        read_in: if(read?(fact), do: number(Repo.get!(DispatchRun, fact.acted_dispatch_run_id))),
        change: nil,
        named: nil
      }
    end)
    |> Enum.concat(linked_thread(work_item))
    |> Enum.sort_by(&{DateTime.to_unix(&1.at, :microsecond), &1.id})
  end

  # The comments of `thread/1` on the change requests linked to `work_item`.
  defp linked_thread(work_item) do
    rows =
      from([f, c] in linked(work_item),
        left_join: n in Node,
        on: n.id == f.adapter_id,
        left_join: m in Node,
        on: m.id == c.adapter_id,
        select: {f, c, coalesce(coalesce(n.title, n.name), coalesce(m.title, m.name)), m}
      )
      |> Repo.all()

    changes = Enum.uniq_by(for({_f, c, _n, _m} <- rows, do: c), & &1.id)
    slots = ChangeRequests.slots(changes)
    titles = titles(work_item.organisation_id, changes)
    others = MapSet.new(for c <- changes, other_work_item?(c), do: c.id)

    for {fact, row, integration, adapter} <- rows do
      named = named(fact)

      %{
        id: fact.id,
        at: fact.reported_at,
        author: fact.comment_author_name,
        text: fact.comment_text,
        url: fact.comment_url,
        integration: integration,
        open: fact.state == :open and row.state == :open,
        acted_by_id: named && fact.acted_by_id,
        acted_at: named && fact.acted_at,
        went: nil,
        went_stage: nil,
        unread: false,
        reading: nil,
        read_in: nil,
        here: fact.acted_work_item_id == work_item.id,
        change: %{
          row: row,
          line:
            Map.merge(slots[row.id], %{id: row.public_id, ref: row.external_ref, url: row.url}),
          noun: adapter && Adapters.change_noun(adapter, List.wrap(row.change_kind)),
          collection: row.path || titles[{row.adapter_id, row.collection}] || row.collection,
          other: MapSet.member?(others, row.id)
        },
        named: named
      }
    end
  end

  # The click on the comment `fact` of a linked change request (`thread/1`).
  defp named(%Fact{acted_at: nil}), do: nil

  defp named(%Fact{acted_dispatch_run_id: id}) when is_binary(id) do
    run = Repo.get!(DispatchRun, id)
    {:started, run, number(run)}
  end

  defp named(%Fact{acted_work_item_id: id} = fact) when is_binary(id) do
    case Apiary.Stages.at_row(Repo.get(WorkItem, id)) do
      %WorkItem{state: :exploring} = work_item ->
        {:waiting, work_item, Apiary.Stages.named_wait(work_item, fact.change_request_id)}

      _gone_or_ended ->
        nil
    end
  end

  defp named(%Fact{}), do: nil

  # The title of each collection of `rows` that has no `path`, by its adapter and ref, in
  # the organisation `organisation_id`: of the live one, else of the one that ended last.
  defp titles(organisation_id, rows) do
    case for %{path: nil} = row <- rows, uniq: true, do: {row.adapter_id, row.collection} do
      [] ->
        %{}

      places ->
        from(s in Collection,
          where: s.organisation_id == ^organisation_id,
          where: s.adapter_id in ^Enum.map(places, &elem(&1, 0)),
          where: s.external_ref in ^Enum.map(places, &elem(&1, 1)),
          where: not is_nil(s.title),
          order_by: [desc_nulls_first: s.ended_at, desc: s.inserted_at],
          select: {{s.adapter_id, s.external_ref}, s.title}
        )
        |> Repo.all()
        |> Enum.reverse()
        |> Map.new()
    end
  end

  # The comments of the change requests linked to `work_item` (`linked_rows/1`), and of
  # those that no run opened, on which a member clicked Start a run from it, whatever
  # their link now.
  defp linked(%WorkItem{id: id} = work_item) do
    linked = from c in linked_rows(work_item), select: c.id
    acted = from c in not_owned(work_item), where: c.origin == :seen, select: c.id

    from f in Fact,
      join: c in ChangeRequest,
      on: c.id == f.change_request_id,
      where: f.kind == @kind,
      where:
        c.id in subquery(linked) or
          (f.acted_work_item_id == ^id and c.id in subquery(acted))
  end

  @doc """
  How many comments `thread/1` gives for `work_item`.
  """
  @spec count(WorkItem.t()) :: non_neg_integer
  def count(%WorkItem{} = work_item),
    do:
      Repo.one(from [f, _c] in of(work_item), select: count(f.id)) +
        Repo.one(from [f, _c] in linked(work_item), select: count(f.id))

  # The comments of the change requests that a run of `work_item` opened and of the one
  # it was taken in from, open or ended, each comment open or cleared.
  defp of(%WorkItem{id: id, source_change_request_id: source}) do
    mine = dynamic([_f, c], c.work_item_id == ^id and c.origin == :run)
    mine = if source, do: dynamic([_f, c], ^mine or c.id == ^source), else: mine

    from f in Fact,
      join: c in ChangeRequest,
      on: c.id == f.change_request_id,
      where: ^mine,
      where: f.kind == @kind
  end

  @doc """
  Where the note of a member's act on the comment `fact` of `work_item` went, read from
  the run that the record keeps (`went_to/2`):

    * `{:session, number, workflow}` - to the run that had not ended at the act, which
      reads it at its next session, by the workflow of the process that starts on
      feedback;
    * `{:run, number, workflow}` - to the run that the act queued: a run of the process
      with a `feedback` start, or the escalation's next round, by the run's workflow;
    * `:stage` - to the stage, as a note of Request changes.
  """
  @spec went(WorkItem.t(), Fact.t()) ::
          {:session | :run, pos_integer | nil, String.t() | nil} | :stage
  def went(%WorkItem{} = work_item, %Fact{acted_dispatch_run_id: run_id, acted_at: acted_at}) do
    run = run_id && Repo.get(DispatchRun, run_id)

    cond do
      is_nil(run) ->
        :stage

      DateTime.compare(run.inserted_at, acted_at) == :lt ->
        feedback = Apiary.Stages.start_entry(Repo.get!(Workspace, work_item.workspace_id))
        {:session, number(run), (feedback && feedback["workflow"]) || run.workflow}

      true ->
        {:run, number(run), run.workflow}
    end
  end

  @doc """
  The name of the stage of `work_item` at the member's act on the comment `fact`: the stage
  the run kept on the comment ran in (`went_to/2`), or, for an act that worked like Request
  changes and kept no run, the stage of the act's trail entry `another_round`
  (`Apiary.Stages.comment_round/4`). nil where neither is kept, or where the process
  version has no such stage.
  """
  @spec went_stage(WorkItem.t(), Fact.t()) :: String.t() | nil
  def went_stage(%WorkItem{} = work_item, %Fact{acted_dispatch_run_id: nil, id: fact_id}) do
    with stage_id when is_binary(stage_id) <- trail_stage_id(work_item, fact_id),
         %{} = document <- run_document(nil, work_item),
         %{"name" => name} when is_binary(name) and name != "" <-
           Apiary.Processes.stage(document, stage_id) do
      name
    else
      _none -> nil
    end
  end

  def went_stage(%WorkItem{} = work_item, %Fact{acted_dispatch_run_id: run_id}) do
    with id when is_binary(id) <- run_id,
         %DispatchRun{} = run <- Repo.get(DispatchRun, id),
         stage_id when is_binary(stage_id) <- Apiary.Stages.run_stage_id(run, work_item),
         %{} = document <- run_document(run, work_item),
         %{"name" => name} when is_binary(name) and name != "" <-
           Apiary.Processes.stage(document, stage_id) do
      name
    else
      _none -> nil
    end
  end

  @doc """
  When a member last ran another round of the stage `stage_id` of `work_item` on one of its
  comments, after `since`, where that act worked like Request changes at the stage's gate:
  the mark of the act has no run (`went_to/2`), and its trail entry `another_round` names
  the stage. nil for none. A Start a run that waits for its run has no such entry.
  """
  @spec last_round(WorkItem.t(), String.t(), DateTime.t()) :: DateTime.t() | nil
  def last_round(%WorkItem{id: id, workspace_id: workspace_id} = work_item, stage_id, since) do
    Repo.one(
      from [f, _c] in of(work_item),
        join: e in Apiary.Audit.Entry,
        on:
          e.workspace_id == ^workspace_id and e.subject_id == ^id and
            e.action == "gate.approve" and
            fragment("?->>'change'", e.details) == "another_round" and
            fragment("?->>'fact_id'", e.details) == type(f.id, :string) and
            fragment("?->>'stage_id'", e.details) == ^stage_id,
        where: f.acted_work_item_id == ^id and f.acted_at > ^since,
        where: is_nil(f.acted_dispatch_run_id),
        select: max(f.acted_at)
    )
  end

  # The stage of the trail entry `another_round` that the act on the comment `fact_id` of
  # `work_item` wrote; nil for none.
  defp trail_stage_id(%WorkItem{id: id}, fact_id) do
    Repo.one(
      from e in Apiary.Audit.Entry,
        where:
          e.subject_id == ^id and e.action == "gate.approve" and
            fragment("?->>'change'", e.details) == "another_round" and
            fragment("?->>'fact_id'", e.details) == ^fact_id,
        order_by: [desc: e.inserted_at],
        limit: 1,
        select: fragment("?->>'stage_id'", e.details)
    )
  end

  # The document of the process version `run` started under, else the work item's.
  defp run_document(%DispatchRun{process_version_id: id}, _work_item) when is_binary(id),
    do: Repo.one(from v in Apiary.Processes.Version, where: v.id == ^id, select: v.document)

  defp run_document(_run, work_item), do: Apiary.Processes.version_for(work_item).document

  @doc """
  Keeps on the comment `fact` the run its note went to at a member's act: the run of the
  `feedback` entry or the escalation's next round that the act queued, or the run that had
  not ended, which reads it; nil for an act that worked like Request changes.
  """
  @spec went_to(Fact.t(), DispatchRun.t() | nil) :: :ok
  def went_to(%Fact{id: id}, run) do
    {1, _rows} =
      Repo.update_all(from(f in Fact, where: f.id == ^id),
        set: [acted_dispatch_run_id: run && run.id]
      )

    :ok
  end

  defp number(%DispatchRun{id: id}),
    do: Repo.one(from r in Run, where: r.dispatch_run_id == ^id, select: max(r.number))
end

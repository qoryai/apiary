defmodule Apiary.WorkItems.Feedback do
  # Feedback is the comments that a person writes on a stage's outputs, one at a time, and
  # sends together.
  #
  # ## The comments not yet sent
  #
  # `add/4`, `change/4` and `delete/3` write a person's comment that is not sent yet
  # (`Apiary.WorkItems.FeedbackDraft`), and `list/2` reads them, oldest first: those of the
  # scope's person in the work item's take in, of every stage. Another person's is
  # `:not_found`, as is one of another workspace. Each write tells the person's pages on
  # `topic/2`.
  #
  # A comment is on the stage the work item is in, the one the page showed (`expect_stage:`,
  # else `:stage_changed`), and keeps the version it was written on. A comment left on a
  # stage that the work item has passed stays, and can be sent once the work item is back in
  # that stage. Writing one asks `work_item.review_comment`, and Qory Apiary checks its
  # place then (`Apiary.WorkItems.Spot`).
  #
  # ## Send
  #
  # `send_all/5` sends the person's comments on the stage with the answers and the changed
  # decisions, in one transaction that queues at most one run of each process. A comment
  # typed and not added, and a change typed and not saved, are sent as typed. A refusal
  # keeps them.
  #
  #   * At the gate of a stage after Explore's, with at least one comment: the decisions are
  #     stored as answers, the comments go into one version of the review comments, and one
  #     Request changes has the criteria they let a run change
  #     (`Apiary.Stages.request_changes/5`, `comments:`). The run starts where Request
  #     changes starts it. While a run that reads notes is going, comments alone can be
  #     sent, and that run reads them.
  #   * Anywhere else: Run another round, with the comments (`Apiary.WorkItems.another_round/5`,
  #     `comments:`). A round has no criteria to open: with a comment that lets a run change
  #     one, it is `{:invalid, :criteria}`.
  #   * An answer to a question that another process waits on starts that process's next run
  #     (`Moves.answers_beside/2`), at any gate and while the stage is escalated. Where that
  #     run reads the comments too, they start no run besides
  #     (`Apiary.Stages.answers_read_notes?/2`). While the stage is escalated, the comments
  #     stay unsent, as it takes none.
  #
  # A review comment that a person's reply opened again also counts as something to send; one
  # that no run has replied to yet does not. With nothing to send it is `:nothing_to_send`.
  # A comment on the whole stage is on the stage's newest run. Where no run ran in the stage
  # it is the note of Request changes, and a round has none to run again: `:no_run`.
  #
  # `plan/5` is what Send would send, and whether it could now.
  #
  # With `stored: false` in `given`, only what `given` has is sent: the comments that the
  # person wrote on the page and has not sent are neither counted nor deleted.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Access, Names, Processes, PublicId, Repo, Stages, WorkItems}
  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{Artifact, ArtifactFile, Version}
  alias Apiary.Stages.NoteCriteria
  alias Apiary.WorkItems.{FeedbackDraft, Moves, Spot, State, WorkItem}

  @max_text 4000

  @typedoc "Why a comment is not written."
  @type refusal ::
          Access.reason()
          | :not_live
          | :stage_changed
          | :store_unavailable
          | {:invalid,
             :spot
             | :version
             | :criteria
             | %{text: :blank | :characters | {:too_long, pos_integer}}
             | %{quote: {:too_long, pos_integer}}}

  @typedoc """
  What a page gives to add a comment: `text`; `version`, the public id of a version of the
  work item's outputs (`av_…`), nil for the whole stage; `spot`, a place in it
  (`t:Apiary.WorkItems.Spot.t/0`), nil for the whole version; and `change_criterion`.
  """
  @type attrs :: %{
          required(:text) => String.t(),
          optional(:version) => String.t() | nil,
          optional(:spot) => map | nil,
          optional(:change_criterion) => boolean
        }

  @typedoc """
  What a page sends beside the comments: `answers`, the answers and the changed decisions by
  question id, and what is typed and not added: `text`, nil or blank for none, on `about`, an
  output or a place in it as `t:attrs/0` has them, nil for the whole stage; `new`, a comment on an output, nil for none; and `changes`, comments being changed, by
  their ids (`fd_…`). One with a blank text is left out.
  """
  @type given :: %{
          optional(:answers) => [Moves.answer_by_id()],
          optional(:text) => String.t() | nil,
          optional(:about) => %{version: String.t(), spot: map | nil} | nil,
          optional(:new) => attrs | nil,
          optional(:changes) => [%{id: String.t(), text: String.t(), change_criterion: boolean}],
          optional(:stored) => boolean
        }

  @typedoc """
  What Send would send: how many answers to open questions, changed decisions, comments (those
  typed count) and comments opened again; `open`, how many sent comments of the stage
  are open, those opened again among them; `act`, what it does, which
  `Apiary.Stages.starts_in/4` takes, with `noted` for whether the run reads feedback;
  `starts`, the arguments of `starts_in/4` for each process whose run it may start, the
  work item at the process's row; and `possible`, `:ok` or the refusal it would get now.
  """
  @type plan :: %{
          answers: non_neg_integer,
          decisions: non_neg_integer,
          comments: non_neg_integer,
          reopened: non_neg_integer,
          open: non_neg_integer,
          act: :request_changes | :next_run,
          noted: boolean,
          starts: [{WorkItem.t(), :request_changes | :next_run, boolean}],
          possible: :ok | {:error, term}
        }

  # max_text/0 is the most characters of a comment.
  @doc false
  @spec max_text() :: pos_integer
  def max_text, do: @max_text

  ## The comments not yet sent

  # topic/2 is the PubSub topic of a person's comments not yet sent on a work item, by the
  # account's id and the work item's: `{:feedback_changed, work item's public id}` arrives.
  @doc false
  @spec topic(Ecto.UUID.t(), Ecto.UUID.t()) :: String.t()
  def topic(user_id, work_item_id), do: "feedback:#{user_id}:#{work_item_id}"

  # subscribe/2 subscribes the caller to the topic of the scope's person (`topic/2`), once.
  @doc false
  @spec subscribe(Scope.t(), WorkItem.t()) :: :ok | {:error, term}
  def subscribe(%Scope{user: %{id: user_id}} = scope, %WorkItem{id: id} = work_item) do
    with :ok <- Access.authorize(scope, :"work_item.read", work_item) do
      topic = topic(user_id, id)
      :ok = Phoenix.PubSub.unsubscribe(Apiary.PubSub, topic)
      Phoenix.PubSub.subscribe(Apiary.PubSub, topic)
    end
  end

  # list/2 is the comments that the scope's person has not sent in the take in of
  # `work_item`, oldest first, each with its version and that version's artifact; [] for a
  # person who may not read the work item.
  @doc false
  @spec list(Scope.t(), WorkItem.t()) :: [FeedbackDraft.t()]
  def list(%Scope{} = scope, %WorkItem{} = work_item) do
    if Access.can?(scope, :"work_item.read", work_item),
      do: Repo.all(from d in of_person(scope, work_item), preload: [version: :artifact]),
      else: []
  end

  # add/4 writes a comment on the stage of `work_item`, `expect_stage:` in `opts` the one
  # the page showed.
  @doc false
  @spec add(Scope.t(), WorkItem.t(), attrs, keyword) ::
          {:ok, FeedbackDraft.t()} | {:error, refusal}
  def add(%Scope{} = scope, %WorkItem{} = work_item, attrs, opts \\ []) do
    with {:ok, work_item} <- held(scope, work_item, opts),
         {:ok, %{version: version} = checked} <- checked(work_item, attrs) do
      %FeedbackDraft{
        public_id: PublicId.generate(FeedbackDraft.prefix()),
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        author_id: scope.user.id,
        take_in: work_item.take_in,
        stage_id: work_item.stage_id,
        version_id: version && version.id
      }
      |> struct!(Map.delete(checked, :version))
      |> PublicId.Insert.insert()
      |> written(scope, work_item)
    end
  end

  # A new comment on the stage of `work_item`, as it is kept.
  defp checked(work_item, %{text: text} = attrs) do
    criterion? = Map.get(attrs, :change_criterion, false)

    with {:ok, text} <- text(text),
         {:ok, version} <- version(work_item, attrs[:version]),
         {:ok, spot} <- Spot.cast(attrs[:spot]),
         :ok <- Spot.check(spot, version),
         :ok <- criterion(work_item, spot, criterion?),
         do: {:ok, %{text: text, version: version, spot: spot, change_criterion: criterion?}}
  end

  # change/4 changes the text of the comment `id` (`fd_…`) of the scope's person, and
  # whether it lets a run change its criterion, where `attrs` has them.
  @doc false
  @spec change(Scope.t(), WorkItem.t(), String.t(), %{
          optional(:text) => String.t(),
          optional(:change_criterion) => boolean
        }) :: {:ok, FeedbackDraft.t()} | {:error, refusal}
  def change(%Scope{} = scope, %WorkItem{} = work_item, id, attrs) do
    with {:ok, draft} <- draft(scope, work_item, id),
         {:ok, held} <- held(scope, work_item, expect_stage: draft.stage_id),
         {:ok, text} <- text(Map.get(attrs, :text, draft.text)),
         criterion? = Map.get(attrs, :change_criterion, draft.change_criterion),
         :ok <- criterion(held, draft.spot, criterion?) do
      draft
      |> Ecto.Changeset.change(text: text, change_criterion: criterion?)
      |> Repo.update(stale_error_field: :id)
      |> case do
        {:error, _sent} -> {:error, :not_found}
        ok -> written(ok, scope, held)
      end
    end
  end

  # delete/3 deletes the comment `id` (`fd_…`) of the scope's person, of any stage.
  @doc false
  @spec delete(Scope.t(), WorkItem.t(), String.t()) :: :ok | {:error, refusal}
  def delete(%Scope{} = scope, %WorkItem{} = work_item, id) do
    with {:ok, draft} <- draft(scope, work_item, id) do
      Repo.delete_all(from d in FeedbackDraft, where: d.id == ^draft.id)
      tell(scope, work_item)
    end
  end

  # The work item read again, at the row whose stage the page showed, for a person who may
  # take `action` on it.
  defp held(scope, %WorkItem{} = work_item, opts, action \\ :"work_item.review_comment") do
    with %WorkItem{} = row <- read(scope, work_item),
         row = Stages.expected_row(row, opts),
         :ok <- Access.authorize(scope, action, row),
         :ok <- if(State.live?(row.state), do: :ok, else: {:error, :not_live}),
         :ok <- if(opts[:expect_stage] == row.stage_id, do: :ok, else: {:error, :stage_changed}) do
      {:ok, row}
    else
      nil -> {:error, :not_found}
      refused -> refused
    end
  end

  defp read(%Scope{organisation: %{id: organisation}, workspace: %{id: workspace}}, %{id: id}) do
    Repo.one(
      from w in WorkItem,
        where: w.id == ^id and w.organisation_id == ^organisation and w.workspace_id == ^workspace
    )
    |> Stages.at_row()
  end

  defp read(%Scope{}, _work_item), do: nil

  defp draft(scope, work_item, id) do
    with :ok <- Access.authorize(scope, :"work_item.read", work_item),
         %FeedbackDraft{} = draft <-
           Repo.one(from d in of_person(scope, work_item), where: d.public_id == ^to_string(id)) do
      {:ok, draft}
    else
      nil -> {:error, :not_found}
      refused -> refused
    end
  end

  defp of_person(%Scope{} = scope, %WorkItem{} = work_item) do
    from d in FeedbackDraft,
      where:
        d.organisation_id == ^scope.organisation.id and d.workspace_id == ^scope.workspace.id and
          d.work_item_id == ^work_item.id and d.author_id == ^scope.user.id and
          d.take_in == ^work_item.take_in,
      order_by: [asc: d.inserted_at, asc: d.id]
  end

  # The version `id` of an output of the work item, with its artifact and its files.
  defp version(_work_item, nil), do: {:ok, nil}

  defp version(%WorkItem{} = work_item, id) do
    Repo.one(
      from v in Version,
        join: a in Artifact,
        on: a.id == v.artifact_id,
        where: v.public_id == ^to_string(id) and not v.withdrawn,
        where: a.work_item_id == ^work_item.id and a.workspace_id == ^work_item.workspace_id,
        preload: [artifact: a, files: ^from(f in ArtifactFile, order_by: f.filename)]
    )
    |> case do
      nil -> {:error, {:invalid, :version}}
      version -> {:ok, version}
    end
  end

  # A comment lets a run change the criterion it is on, where the criteria are locked.
  defp criterion(_work_item, _spot, false), do: :ok

  defp criterion(work_item, %{"criterion" => _id}, true) do
    if locked?(work_item), do: :ok, else: {:error, {:invalid, :criteria}}
  end

  defp criterion(_work_item, _spot, _other), do: {:error, {:invalid, :criteria}}

  defp locked?(%WorkItem{stage_id: stage_id} = work_item) do
    case Processes.version_for(work_item) do
      %{document: document} when is_binary(stage_id) -> NoteCriteria.locked?(document, stage_id)
      _none -> false
    end
  end

  # A comment as the review comments keep it (`$defs/text` of their schema): its line breaks
  # line feeds, trimmed, 1 to `@max_text` code points.
  defp text(text) when is_binary(text) do
    if Names.refused?(text, lines: :crlf) do
      {:error, {:invalid, %{text: :characters}}}
    else
      text = text |> String.replace("\r\n", "\n") |> String.trim()

      cond do
        text == "" -> {:error, {:invalid, %{text: :blank}}}
        long?(text) -> {:error, {:invalid, %{text: {:too_long, @max_text}}}}
        true -> {:ok, text}
      end
    end
  end

  defp long?(text),
    do: byte_size(text) > 4 * @max_text or length(String.codepoints(text)) > @max_text

  defp written({:ok, _draft} = ok, scope, work_item) do
    tell(scope, work_item)
    ok
  end

  defp tell(%Scope{user: %{id: user_id}}, %WorkItem{id: id, public_id: public_id}) do
    Phoenix.PubSub.broadcast(Apiary.PubSub, topic(user_id, id), {:feedback_changed, public_id})
  end

  ## Send

  # send_all/5 sends (the moduledoc). `attempt` is the take in's latest run as the page read
  # it, and `expect_stage:` in `opts` the stage it showed. A comment of `given` that cannot be
  # kept is `{:form, id, refusal}`, `id` nil for the new one: nothing is sent. Where the
  # answers went and the comments stay unsent (the moduledoc), it is
  # `{:ok, work_item, :comments_left}`.
  @doc false
  @spec send_all(Scope.t(), WorkItem.t(), pos_integer | nil, given, keyword) ::
          {:ok, WorkItem.t()} | {:ok, WorkItem.t(), :comments_left} | {:error, term}
  def send_all(%Scope{} = scope, %WorkItem{} = work_item, attempt, given, opts \\ []) do
    answers = Map.get(given, :answers) || []

    with {:ok, row} <- held(scope, work_item, opts, :"work_item.read"),
         {beside, answers} = Moves.answers_beside(row, answers),
         {:ok, %{comments: comments} = counts} <- counts(scope, row, answers, given),
         counts = with_answers(counts, row, beside),
         :ok <- if(beside == [] and nothing?(counts), do: {:error, :nothing_to_send}, else: :ok),
         act = if(not nothing?(counts), do: act(row, counts)),
         opts = Keyword.put(opts, :answered, rows(beside)),
         {:ok, sent} <-
           with_beside(scope, row, beside, fn ->
             if act, do: go(scope, row, attempt, answers, given, act, opts), else: {:ok, row}
           end) do
      # Request changes tells of the stage; the document it wrote is told as a move's. What
      # one transaction with other rows wrote is told once it is stored.
      if act == :request_changes or beside != [], do: Moves.tell(sent)
      tell(scope, sent)
      if counts.comments < comments, do: {:ok, sent, :comments_left}, else: {:ok, sent}
    end
  end

  # `counts`, what the stage gets, where the send also answers another process (`beside`):
  # comments only at its gate, and no round for reopened comments alone.
  defp with_answers(counts, _row, []), do: counts

  defp with_answers(counts, row, _beside) do
    counts =
      if row.stage_state == :at_gate,
        do: counts,
        else: %{counts | comments: 0, whole?: false, ticked?: false}

    if counts.answers + counts.decisions + counts.comments == 0,
      do: %{counts | reopened: 0},
      else: counts
  end

  # The process rows of the parts of `beside`.
  defp rows(beside), do: for({at, _answers} <- beside, do: Stages.process_row(at))

  # `go`, what the work item's stage gets, then each part of `beside`, the answers to the
  # questions of another process, at its row (`Moves.answers_beside/2`): all or nothing.
  defp with_beside(_scope, _row, [], go), do: go.()

  defp with_beside(scope, _row, beside, go) do
    Repo.transact(fn ->
      Enum.reduce_while(beside, go.(), fn
        {at, answers}, {:ok, _sent} -> {:cont, Moves.answer_beside(scope, at, answers)}
        _part, refused -> {:halt, refused}
      end)
    end)
  end

  # plan/5 is what `send_all/5` would do with the same arguments.
  @doc false
  @spec plan(Scope.t(), WorkItem.t(), pos_integer | nil, given, keyword) ::
          {:ok, plan} | {:error, term}
  def plan(%Scope{} = scope, %WorkItem{} = work_item, attempt, given, opts \\ []) do
    answers = Map.get(given, :answers) || []

    with {:ok, row} <- held(scope, work_item, opts, :"work_item.read"),
         {beside, answers} = Moves.answers_beside(row, answers),
         {:ok, counts} <- counts(scope, row, answers, given),
         counts = with_answers(counts, row, beside),
         {:ok, all} <- counts_beside(counts, beside) do
      act = act(row, counts)
      alone? = beside != [] and nothing?(counts)
      noted = counts.comments + counts.reopened > 0

      possible =
        with :ok <- may(scope, row, all),
             do: if(alone?, do: :ok, else: possible(scope, row, attempt, counts, act, opts))

      stage? =
        not alone? and
          not (act == :request_changes and Stages.answers_read_notes?(row, rows(beside)))

      {:ok,
       all
       |> Map.take([:answers, :decisions, :comments, :reopened, :open])
       |> Map.merge(%{act: act, noted: noted, possible: possible})
       |> Map.put(
         :starts,
         if(stage?, do: stage_starts(row, counts, act, noted), else: []) ++
           for({at, _answers} <- beside, do: {at, :next_run, false})
       )}
    end
  end

  # What the send to the stage starts, as `starts` of `t:plan/0`: Request changes starts
  # one run, and a round the run of each row that `Moves.round_rows/3` names, where the
  # comments are for the row of the work item.
  defp stage_starts(row, _counts, :request_changes, noted), do: [{row, :request_changes, noted}]

  defp stage_starts(row, counts, :next_run, noted) do
    for id <- Moves.round_rows(row, counts.questions, counts.comments > 0) do
      if id == Stages.process_row(row),
        do: {row, :next_run, noted},
        else: {Stages.at_row(row, id), :next_run, false}
    end
  end

  # `counts` with what the parts of `beside` would write (`Moves.answers_beside/2`).
  defp counts_beside(counts, beside) do
    Enum.reduce_while(beside, {:ok, counts}, fn {at, answers}, {:ok, counts} ->
      case Moves.answer_counts(at, answers) do
        {:ok, more} ->
          answers = counts.answers + more.answers

          {:cont,
           {:ok, %{counts | answers: answers, decisions: counts.decisions + more.decisions}}}

        refused ->
          {:halt, refused}
      end
    end)
  end

  # The comments to send, as rows of which the typed ones are not stored: `drafts`, the
  # person's on the stage, with their changes, then the new one and the one of `text`.
  defp typed(row, drafts, given) do
    with {:ok, drafts} <- changed(row, drafts, typed_in(given[:changes])),
         {:ok, new} <- new(row, typed_in(given[:new])),
         {:ok, last} <- last(row, given[:about], typed_in(%{text: given[:text] || ""})),
         do: {:ok, drafts ++ new ++ last}
  end

  # What `given` has with a text.
  defp typed_in(given) do
    for %{text: text} = one <- List.wrap(given),
        text(text) != {:error, {:invalid, %{text: :blank}}},
        do: one
  end

  defp changed(row, drafts, changes) do
    Enum.reduce_while(changes, {:ok, drafts}, fn %{id: id} = change, {:ok, drafts} ->
      with at when is_integer(at) <- Enum.find_index(drafts, &(&1.public_id == id)),
           {:ok, text} <- text(change.text),
           :ok <- criterion(row, Enum.at(drafts, at).spot, change.change_criterion) do
        new = %{text: text, change_criterion: change.change_criterion}
        {:cont, {:ok, List.update_at(drafts, at, &Map.merge(&1, new))}}
      else
        nil -> {:halt, {:error, {:form, id, :not_found}}}
        {:error, reason} -> {:halt, {:error, {:form, id, reason}}}
      end
    end)
  end

  defp new(_row, []), do: {:ok, []}

  defp new(row, [attrs]) do
    case checked(row, attrs) do
      {:ok, checked} -> {:ok, [struct!(FeedbackDraft, checked)]}
      {:error, reason} -> {:error, {:form, nil, reason}}
    end
  end

  defp last(_row, _about, []), do: {:ok, []}

  defp last(row, about, [text]) do
    with {:ok, checked} <- checked(row, Map.merge(about || %{}, text)),
         do: {:ok, [struct!(FeedbackDraft, checked)]}
  end

  # What there is to send: the numbers of `t:plan/0`, and whether a comment is on the whole
  # stage (`whole?`) and whether one lets a run change its criterion (`ticked?`).
  defp counts(scope, row, answers, given) do
    stored = Repo.all(from d in on_stage(scope, row, given), preload: [version: :artifact])

    with {:ok, comments} <- typed(row, stored, given),
         {:ok, counts} <- Moves.answer_counts(row, answers),
         {:ok, sent} <- Moves.open_comments(row) do
      {:ok,
       counts
       |> Map.merge(sent)
       |> Map.merge(%{
         comments: length(comments),
         whole?: Enum.any?(comments, &is_nil(&1.version)),
         ticked?: Enum.any?(comments, & &1.change_criterion)
       })}
    end
  end

  defp something(scope, row, answers, given) do
    with {:ok, counts} <- counts(scope, row, answers, given),
         do: if(nothing?(counts), do: {:error, :nothing_to_send}, else: {:ok, counts})
  end

  defp nothing?(counts),
    do: counts.answers + counts.decisions + counts.comments + counts.reopened == 0

  # The person's comments on the stage the work item is in; none with `stored: false`.
  defp on_stage(scope, row, %{stored: false}),
    do: from(d in of_person(scope, row), where: false)

  defp on_stage(scope, %WorkItem{stage_id: nil} = row, _given),
    do: from(d in of_person(scope, row), where: is_nil(d.stage_id))

  defp on_stage(scope, %WorkItem{stage_id: stage_id} = row, _given),
    do: from(d in of_person(scope, row), where: d.stage_id == ^stage_id)

  # Request changes stands for comments, so a gate with none runs a round.
  defp act(row, %{comments: comments}) do
    if comments > 0 and Stages.on?() and Stages.later_gate?(row),
      do: :request_changes,
      else: :next_run
  end

  # What the moves ask of the person: an answer is every member's, a comment is not.
  defp may(scope, row, counts) do
    answers? = counts.answers + counts.decisions > 0

    with :ok <- if(answers?, do: Access.authorize(scope, :"work_item.answer", row), else: :ok),
         do:
           if(answers? and counts.comments == 0,
             do: :ok,
             else: Access.authorize(scope, :"work_item.review_comment", row)
           )
  end

  defp possible(scope, row, attempt, counts, act, opts) do
    cond do
      nothing?(counts) ->
        {:error, :nothing_to_send}

      act == :request_changes ->
        with {:ok, going?} <- Stages.changes_possible(scope, row, opts),
             do: decisions_possible(row, attempt, counts, going?)

      counts.ticked? ->
        {:error, {:invalid, :criteria}}

      true ->
        with :ok <- Moves.round_possible(row, attempt, counts.whole?) do
          rows = Moves.round_rows(row, counts.questions, counts.comments > 0)
          if Stages.running_beside(row, rows), do: {:error, :running}, else: :ok
        end
    end
  end

  defp decisions_possible(_row, _attempt, %{answers: 0, decisions: 0}, _going?), do: :ok
  defp decisions_possible(_row, _attempt, _counts, true), do: {:error, :running}

  defp decisions_possible(row, attempt, _counts, false),
    do: Moves.round_possible(row, attempt, false)

  # Under the work item's lock, the comments are read and deleted by the move that sends
  # them, so of two Sends the second finds none.
  defp go(scope, row, attempt, answers, given, act, opts) do
    case act do
      :request_changes ->
        Stages.request_changes(
          scope,
          row,
          nil,
          nil,
          opts ++
            [
              comments: fn held, going? ->
                with :ok <- if(going? and answers != [], do: {:error, :running}, else: :ok),
                     {:ok, [_ | _] = placed, criteria} <- take(scope, held, given),
                     {:ok, placed, note} <- noted(held, placed),
                     :ok <- Moves.with_changes(scope, held, attempt, answers, placed) do
                  {:ok, criteria, note}
                else
                  {:ok, [], _criteria} -> {:error, :nothing_to_send}
                  refused -> refused
                end
              end
            ]
        )

      :next_run ->
        WorkItems.another_round(
          scope,
          row,
          attempt,
          %{
            answers: answers,
            comments: fn held ->
              with {:ok, _counts} <- something(scope, held, answers, given) do
                case take(scope, held, given) do
                  {:ok, placed, []} -> {:ok, placed}
                  {:ok, _placed, _criteria} -> {:error, {:invalid, :criteria}}
                  refused -> refused
                end
              end
            end
          },
          opts
        )
    end
  end

  # The comments to send, the stored ones deleted, and the criteria that they let a run change.
  defp take(scope, held, given) do
    drafts =
      Repo.all(
        from d in on_stage(scope, held, given),
          lock: "FOR UPDATE",
          preload: [version: :artifact]
      )

    with {:ok, comments} <- typed(held, drafts, given) do
      Repo.delete_all(from d in FeedbackDraft, where: d.id in ^Enum.map(drafts, & &1.id))
      criteria = for %{change_criterion: true, spot: %{"criterion" => id}} <- comments, do: id
      {:ok, Enum.map(comments, &placed/1), Enum.uniq(criteria)}
    end
  end

  # The comments of `placed` that the review comments keep, and the note of Request changes:
  # those on the whole stage where no run ran in it, as one text; else nil.
  defp noted(held, placed) do
    {whole, others} = Enum.split_with(placed, &is_nil(&1.on))

    if whole == [] or Moves.ran?(held) do
      {:ok, placed, nil}
    else
      with {:ok, note} <- whole |> Enum.map_join("\n\n", & &1.text) |> text(),
           do: {:ok, others, note}
    end
  end

  defp placed(%FeedbackDraft{version: nil, text: text}), do: %{on: nil, text: text}

  defp placed(%FeedbackDraft{version: version, spot: spot, text: text}),
    do: %{on: Spot.on(version, spot), text: text}
end

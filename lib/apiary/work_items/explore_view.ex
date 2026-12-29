defmodule Apiary.WorkItems.ExploreView do
  # ExploreView reads Explore for one work item as the work item pages draw it
  # (`ApiaryWeb.WorkItemComponents`): plain maps, people by the ids of their accounts,
  # runs by their public ids (`rn_…`) and questions by their position. `Apiary.WorkItems`
  # asks it once it has checked who reads. It writes nothing.
  #
  # ## `explore/2`
  #
  # Where Explore stands, at `now`:
  #
  #   * `status`: for a live work item, `Apiary.WorkItems.Explore.status/3` of its current
  #     take in; for an ended one, its state (`:closed` or `:undone`);
  #   * `stage`: nil for a live work item; for an ended one, the stage its close
  #     recorded (`:explore`, `:confirm` or `:shape`), `:explore` for an undo, and for an
  #     end that recorded none, the stage its current take in was at;
  #   * `ended_reason`: for a work item the instance closed, the reason its `:closed` event
  #     gives (`"adapter_removed"`, `"last_stage_done"` or `"ticket_closed"`); nil
  #     otherwise;
  #   * `ended_by_id` and `ended_at`: for an ended work item, who ended it, nil where the
  #     instance closed it, and when, by its latest event of the kind of its state; nil for
  #     a live one;
  #   * `take_in`: the current take in, and `previous`, how the work item had ended before
  #     it (`:closed` or `:undone`), nil for a first take in;
  #   * `run`: the latest run of the current take in, nil for none, and `earlier_runs` the
  #     runs before it, oldest first, each a run map (below);
  #   * `earlier_take_ins`: the take ins before the current one, oldest first, each with who
  #     took it in and when (`taken_in_by_id`, `taken_in_at`), how it ended (`ended`, the
  #     kind of its end's event), who ended it and when (`ended_by_id`, nil where no
  #     person did, `ended_at`), the reason the instance gave for a close
  #     (`ended_reason`), and its runs, each a run map;
  #   * `answers_by_ids`: who answered within the current take in, in the order they first
  #     answered, nil for an account whose row is gone;
  #   * `confirmed_by_id` and `confirmed_at`, the current take in's confirmation, nil for
  #     none;
  #   * `proposal`: the newest proposal of the current take in, `%{version:, message:,
  #     version_id:, images:}` (`Apiary.WorkItems.Explore.proposal/2`), the version its
  #     latest run stands at, or the one in its confirmation; nil for none. A result
  #     stored before runs pushed their proposal as an artifact has `message` alone;
  #   * `questions`: the questions of the work item's newest questions that a run of the
  #     current take in wrote (`asked.run`) or reopened last (the `reopened.run` of the
  #     last entry of its `history` that has one), in their order, each `%{id:, number:,
  #     text:, context:, about:, options:, state:, asked_run:, run:, run_attempt:,
  #     run_workspace_id:, run_target_id:, stage_id:, answer:, history:, follows:,
  #     decision:}`: `about` what the question is
  #     about as the document has it (`{"work_item" => true}`, or an output's `type` and
  #     `name` with an `item` where it has one), nil for none; `run`
  #     the number of the run that wrote
  #     or reopened it last, `run_workspace_id` the workspace of that run,
  #     `run_target_id` the id of its target, nil for none, `stage_id` the
  #     stage of that run, `number` its place from 1 in the order the questions were
  #     asked (`shown_numbers/1`), `state` `:open`,
  #     `:answered`, `:decided` or `:withdrawn`, `decision` nil or the run's choice,
  #     `%{option:, reason:, run:, at:}`, kept after a member answered, `answer` nil or
  #     `%{option:, recommended:, note:, by_id:, by:, at:}` (`by_id` by the move that
  #     wrote it, nil where none matches, `by` the name in the document), `history` its
  #     earlier answers in the same form, and `follows` the
  #     numbers of the questions it follows, among these questions; and
  #     `questions_version`, the number of that version, nil for none;
  #   * `review_comments`: the review comments of the current take in, oldest first, each
  #     `%{id:, on:, artifact:, name:, text:, by_id:, at:, version:, run:, attempt:, stage_id:,
  #     state:, reopened:, replies:}`: `on` what it is on, as its document has it
  #     (`Apiary.WorkItems.Spot.on/2`), `artifact` the type it is on, `name` that artifact's
  #     name and `version` its version, all nil for a review comment on the whole round of
  #     a run, whose `run` is that run's number, `attempt` its attempt and `stage_id` the
  #     stage it ran at (all three nil for an output's),
  #     `state` `:open` or `:closed`, `reopened` true for an open one a run replied to,
  #     and each reply `%{run:, by_id:, text:, at:, outcome:, question:,
  #     question_number:, version:}`: a run's with its number, its `outcome`
  #     (`:changed`, `:answered`, `:declined` or `:asked`, with the question's id and
  #     number) and the version of the comment's type that run stood at; a member's with
  #     `by_id` and that type's version the take in's latest run stood at when it was
  #     written.
  #
  # A run map: `id` and `number` (its registered run's public id and number, both nil for
  # a run with none: one waiting, or one that ended before its handover), `workspace_id`, the workspace it was queued in, where it stays
  # when its work item moves, `stage_id`, the stage it ran at, `attempt`, `of`, `state`
  # (`Apiary.WorkItems.Explore.run_state/1`), `paused`, for a paused run that a run
  # continues, why it paused and the run that continues it (`Apiary.Dispatches.Pause`),
  # else nil, `place` (`Apiary.WorkItems.Explore.step/4`),
  # `started_at`, `ended_at`, `duration_ms`, how long it took once it ended, `outcome`,
  # `end_cause`, the end cause of its run of the queue (nil while it has not ended),
  # `end_detail`, the code that end kept, nil for none (a gateway's refusal code, such as
  # `"model_key_missing"`, for `run_refused`), `adapter_failure`, the call to an adapter
  # the run stopped at, nil for none (`%{adapter: title, cause: cause, call: path, code:
  # code}`, the adapter's title by `Apiary.Adapters.title/1`), `harness_failure`, why its
  # harness walk failed, nil for none (`%{code: code, source: source or nil, rule: rule or
  # nil, adapter: title, the name the walk kept, or nil, organisation: name, workspace:
  # name}`, `Apiary.Harnesses.RunHarness`, the names of the run's organisation and
  # workspace), `workflow_gap`, for a run that ended `workflow_not_in_harness`, the
  # workflow its harness had no skill for and where that harness came from
  # (`Apiary.Harnesses.WorkflowGap`), nil for any other run, `read_needs`, for a run qory
  # closed with a `read_needs_*` reason, the reason and whether the run's pool is the
  # instance's (`Apiary.Runs.ReadNeeds`), nil for any other run, `write_needs`, for a run
  # qory closed with `write_needs_wall`, the same facts (`Apiary.Runs.WriteNeeds`), nil for
  # any other run,
  # and by what it gave: `proposal`, `%{message: text}`, the Markdown of the newest version
  # of the work item's proposal a run of the take in up to it pushed, nil for none, with
  # `version`, that version's number (`Apiary.WorkItems.Explore.proposal_version/3`), nil
  # for none; `questions`, each `%{public_id: position, text: question, options:
  # [%{title:, explanation:, recommended:}], answer: answer or nil, custom: true, false or
  # nil, recommended: whether the answer is the option the run recommends}`, for a
  # run that asked: where its questions wait, the open questions of the work item's
  # newest questions that a run of the current take in wrote or reopened last, which
  # `Apiary.WorkItems.Moves.answer/4` refers to by position, else the questions it wrote
  # or reopened, also those a later run reopened again, and those answered at it
  # (`Apiary.Explore.Questions`, `Apiary.Explore.Given`), each with its answer given at
  # the run; and `answered_by_id` and `answered_at` once a member answered at it;
  # `sent`, true for a run that a send of the review comments at the run before it
  # started, with `sent_by_id`, the member who sent them, and `sent_count`, how many, nil
  # for any other run; `after_answers`, whether answers started it (`after_answers?/2`);
  # `process`, the workflow of the process that starts besides at take in whose sessions
  # the run runs alone, nil for a run of the stage. A
  # confirmed run's proposal is the version in its confirmation. A run that ended before
  # Explore's runs pushed artifacts shows the proposal in its result, and no questions.
  # `wrote` is the version of the proposal the run pushed, nil for none, with
  # `wrote_proposal`, that version in the form of the top-level `proposal`, without
  # `version`, and `asked` how many questions of the newest questions it wrote or
  # reopened, also those a later run reopened again: both read from the artifacts the
  # run pushed, so a run that failed after it pushed them has them too. The versions of
  # the proposal the runs stand at, and whether each has a Markdown file, are read in one
  # query (`pushed/1`). Of the proposals' texts, only the newest proposal's is read from
  # the store: a `proposal` or `wrote_proposal` of another version is `%{message: nil,
  # unread: version, kept: message}`, `kept` the `message` of its result or nil, until
  # the page opens its fold and reads it (`proposals/2`, `with_proposals/2`); a `proposal`
  # whose read found no text shows `kept`, and stays unread. A version with no Markdown
  # file is not left unread: its `wrote_proposal` is nil, and its `proposal` is
  # `%{message: kept}`.
  #
  # ## `thread/2`
  #
  # What happened to the work item at Explore, in the order it happened, for the Thread:
  # each entry a map with its `kind` and `at`, and by kind:
  #
  #   * the events of the work item: `:taken_in` (`actor_id`, `take_in`, `again`,
  #     `owner_id`, who owned the work item in that take in, and `first_instruction` for
  #     the current take in, nil for an earlier one),
  #     `:answered` (`actor_id`, `run`, `questions` with their answers, `comment`, the
  #     text of a review comment or a reply, nil for answers, `artifact`, the type it is
  #     on, and `reply`, true for a reply; a send of the review comments has no entry),
  #     `:explore_again`
  #     (`actor_id`, `run`, the run it started), `:confirmed` (`actor_id`, `changed`),
  #     `:closed` (`actor_id`, nil for the instance, `stage`, nil where none was recorded,
  #     and the instance's `reason`, nil for a person),
  #     `:undone` (`actor_id`);
  #   * the runs: `:started` (`run`, `start`: nil for a take in's first run,
  #     `:review_comments` for a run a send of the review comments queued, `:answers` for
  #     a run after answers, `:again` for any other), at its start, for a run handed over;
  #     then at its end `:asked` (`run`, `questions`, the questions it wrote or reopened,
  #     `duration_ms`), `:proposed` (`run`, `duration_ms`, `owner_id`), `:no_result`
  #     (`run`, `outcome`, the end cause and its code, `end_cause` and `end_detail`, as a
  #     run map has them, `wrote`, the version of the proposal a failed run pushed
  #     before it failed, nil for none, and `agent_not_started`, whether the run's agent
  #     did not start), `:lost` (`run`, and `machine_lost`, whether its machine stopped
  #     responding), `:time_limit` or `:cancelled` (`run`). A
  #     run that waits on an earlier run's open questions and wrote or reopened none ends as
  #     `:proposed` with no `owner_id` where it wrote a proposal, as `:replied` (`run`,
  #     `replies`, how many replies to review comments it wrote, `duration_ms`) where it
  #     wrote none but at least one such reply, else as `:no_result` with `outcome`
  #     `:none`.
  #
  # A run at a stage after Explore's starts with `start` nil where the run before it ran at
  # another stage. Where it gave no result, it ends as `:asked` where it wrote questions,
  # and with no entry where it pushed a version of an output: its outputs are its result.
  #
  # `run` is `%{id, workspace_id, stage_id, stage_name, attempt, of}`, `stage_id` the stage
  # it ran at, nil for none, and `stage_name` that stage's name in the run's process
  # version, the workflow's name for a start run (`Apiary.Stages.start_run/3`), nil for a
  # run with neither. A run that has not ended, or reads as running, has no entry at its end.
  #
  # Who owned the work item in a take in is its owner for the current take in; for an
  # earlier one, the owner the next take in found (its `:taken_in` event's `before`). A
  # current take in that was a take in again and was undone gave its owner back to the
  # one before, and no record keeps the owner it had: nil.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Processes, Repo}
  alias Apiary.Artifacts.{Artifact, ArtifactFile, Version}
  alias Apiary.Dispatches.{DispatchRun, Pause}
  alias Apiary.Harnesses.{RunHarness, WorkflowGap}
  alias Apiary.Accounts.User
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{ReadNeeds, WriteNeeds}
  alias Apiary.Explore.{Given, Questions, ReviewComments}
  alias Apiary.Stages.{StopCause, Withdrawals}
  alias Apiary.WorkItems.{Explore, Proposal, State, WorkItem}

  # The type and name of the artifact that is the proposal.
  @proposal {"proposal", "main"}

  @ends [:closed, :undone]

  # explore/4 is where Explore stands for `work_item` at `now` (the moduledoc), for
  # `reader` (`Apiary.Stages.StopCause.reader/1`), whose action each run's `action` is;
  # with none, no run has one. `user` is that person, whom a run's `starts` may name.
  @doc false
  @spec explore(WorkItem.t(), DateTime.t(), StopCause.reader() | nil, User.t() | nil) :: map
  def explore(
        %WorkItem{id: id, take_in: take_in} = work_item,
        %DateTime{} = now,
        reader \\ nil,
        user \\ nil
      ) do
    steps = Explore.steps(id, :all, now)
    by_take_in = Enum.group_by(steps, & &1.take_in)
    current = Map.get(by_take_in, take_in, [])
    confirmations = confirmations(id)
    confirmation = confirmations[take_in]
    events = Explore.events(id)
    live? = State.live?(work_item.state)
    status = Explore.status(current, not is_nil(confirmation), work_item)

    ctx =
      work_item
      |> context(steps, events, (live? and status == :questions) && List.last(current), user)
      |> Map.put(:reader, reader)

    read = newest_read(id, List.last(current), confirmation, ctx)
    taken = take_ins(events)
    runs = Enum.map(current, &run_view(&1, ctx, confirmation, work_item, read))
    earlier = earlier_take_ins(work_item, taken, by_take_in, ctx, {take_in, confirmations}, read)

    %{
      status: if(live?, do: status, else: work_item.state),
      stage: unless(live?, do: ended_stage(work_item, events, current, confirmation)),
      ended_reason: unless(live?, do: ended_reason(work_item, events)),
      ended_by_id: unless(live?, do: ended_by_id(work_item, events)),
      ended_at: unless(live?, do: ended_at(work_item, events)),
      take_in: take_in,
      previous: previous(taken, take_in),
      run: List.last(runs),
      answer_attempt: answer_attempt(work_item, current),
      earlier_runs: Enum.drop(runs, -1),
      earlier_take_ins: earlier,
      answers_by_ids:
        for(%{kind: :answer, take_in: ^take_in, by_id: by_id} <- ctx.given, do: by_id)
        |> Enum.uniq(),
      confirmed_by_id: confirmation && confirmation.confirmed_by_id,
      confirmed_at: confirmation && confirmation.confirmed_at,
      proposal: newest_proposal(work_item, List.last(runs), ctx, read),
      questions: questions_view(ctx),
      questions_version: ctx.questions_version,
      review_comments: review_comments(ctx, take_in)
    }
  end

  # The attempt of the latest run of the taken-in row, which a member's move on the card
  # names, as the move reads it (`Explore.current/2`), where a run of another process came
  # after it; nil for none, or where it is the latest run (`run`).
  defp answer_attempt(work_item, current) do
    row_run? = Apiary.Stages.row_run?(work_item)

    case current |> Enum.filter(&row_run?.(&1.dispatch_run)) |> List.last() do
      nil -> nil
      latest -> if latest != List.last(current), do: latest.attempt
    end
  end

  # newest_outputs/3 is the newest version of each of `types` that a run of `work_item`'s
  # current take in pushed at the stage `stage_id`, a stage after Explore's, by type, of the
  # artifact named `main`. A type with none has no entry, and so has a type whose `main` is
  # withdrawn; a version that does not count counts for none
  # (`Apiary.WorkItems.Explore.counted_versions/3`).
  @doc false
  @spec newest_outputs(WorkItem.t(), String.t(), [String.t()]) :: %{String.t() => pos_integer}
  def newest_outputs(%WorkItem{id: id, take_in: take_in}, stage_id, types)
      when is_binary(stage_id) and is_list(types) do
    for {type, "main", number} <- Explore.counted_versions(id, take_in, {stage_id, false}),
        type in types,
        reduce: %{} do
      newest -> Map.update(newest, type, number, &max(&1, number))
    end
  end

  # output/4 is version `number` of `work_item`'s artifact of `type` named `name` as the
  # page shows it (`message`, its Markdown; `version_id`; `images`), nil for none.
  @doc false
  @spec output(WorkItem.t(), String.t(), pos_integer, String.t()) :: map | nil
  def output(%WorkItem{id: id}, type, number, name \\ "main")
      when is_binary(type) and is_integer(number) and is_binary(name),
      do: id |> Explore.document(type, number, name) |> shown_document()

  # The text of the newest proposal of the current take in, the one version of the
  # proposal that `explore/2` reads from the store: by its number, as the page shows it
  # (`shown_proposal/2`); empty for none. The proposals of the earlier runs are read
  # where the page opens their fold (`proposals/2`, `with_proposals/2`).
  defp newest_read(_id, nil, _confirmation, _ctx), do: %{}

  defp newest_read(id, step, confirmation, ctx) do
    version =
      case confirmed_result(step, confirmation) do
        %{} = result -> result["proposal_version"] || version(step, ctx)
        nil -> version(step, ctx)
      end

    if is_integer(version), do: %{version => shown_proposal(id, version)}, else: %{}
  end

  # proposals/2 is versions `versions` of `work_item`'s proposal as the page shows them,
  # by number: `%{message:, version_id:, images:}`, nil for a version with no text, read
  # once each, for the folds the page opens.
  @doc false
  @spec proposals(WorkItem.t(), [pos_integer]) :: %{pos_integer => map | nil}
  def proposals(%WorkItem{id: id}, versions) when is_list(versions),
    do: Map.new(versions, &{&1, shown_proposal(id, &1)})

  # with_proposals/2 is `explore`, as `explore/2` returns it, with the proposals of
  # `texts` (`proposals/2`) in the runs that show them: an earlier run's `wrote_proposal`
  # and `proposal`, and the `proposal` of an earlier take in's run, which the page draws
  # in that take in's fold, that `explore/2` left unread (`:unread`, the version's
  # number), each filled where `texts` has its version.
  @doc false
  @spec with_proposals(map, %{pos_integer => map | nil}) :: map
  def with_proposals(explore, texts) when texts == %{}, do: explore

  def with_proposals(explore, texts) do
    filled = &(&1 |> filled(:wrote_proposal, texts) |> filled(:proposal, texts))
    taken = &filled(&1, :proposal, texts)

    %{
      explore
      | earlier_runs: Enum.map(explore.earlier_runs, filled),
        earlier_take_ins:
          Enum.map(explore.earlier_take_ins, &%{&1 | runs: Enum.map(&1.runs, taken)})
    }
  end

  defp filled(run, key, texts) do
    with %{unread: version} = unread <- Map.get(run, key),
         {:ok, shown} <- Map.fetch(texts, version) do
      Map.put(run, key, read_proposal(key, shown, unread))
    else
      _kept -> run
    end
  end

  # A proposal read for its fold, as the page shows it. A read that found no text leaves
  # the proposal unread, so the next open reads it again: a `wrote_proposal` stays as it
  # was, and a `proposal` shows the `message` of its result until then.
  defp read_proposal(_key, %{message: text} = shown, _unread) when is_binary(text), do: shown
  defp read_proposal(:wrote_proposal, _none, unread), do: unread
  defp read_proposal(:proposal, _none, unread), do: %{unread | message: unread.kept}

  # The newest proposal of the current take in: the one its latest run stands at, or the
  # one in its confirmation; nil for none. `read` has that version, by number
  # (`newest_read/4`), so it is not read again.
  defp newest_proposal(_work_item, nil, _ctx, _read), do: nil

  defp newest_proposal(
         %WorkItem{id: id},
         %{proposal: %{message: message}, version: version},
         _ctx,
         read
       )
       when is_binary(message) do
    case read_version(id, version, read) do
      {%{} = proposal, _read} -> Map.put(proposal, :version, version)
      _kept -> %{version: version, message: message}
    end
  end

  defp newest_proposal(%WorkItem{id: id, take_in: take_in}, %{attempt: attempt}, ctx, read) do
    with version when is_integer(version) <- version_at(take_in, attempt, ctx),
         {%{} = proposal, _read} <- read_version(id, version, read) do
      Map.put(proposal, :version, version)
    else
      _none -> nil
    end
  end

  # Version `version` of the work item `id`'s proposal as the page shows it, from `read`,
  # the versions read already, by number; a version not in it is read and added. `{nil,
  # read}` for no version.
  defp read_version(_id, nil, read), do: {nil, read}

  defp read_version(id, version, read) do
    case Map.fetch(read, version) do
      {:ok, shown} ->
        {shown, read}

      :error ->
        shown = shown_proposal(id, version)
        {shown, Map.put(read, version, shown)}
    end
  end

  # Version `version` of the work item `id`'s proposal as the page shows it (`message`,
  # its Markdown; `version_id`; `images`, its image files' filenames), nil for none.
  defp shown_proposal(id, version), do: id |> Explore.proposal(version) |> shown_document()

  defp shown_document(%{text: text, version_id: version_id, images: images}),
    do: %{message: text, version_id: version_id, images: images}

  defp shown_document(nil), do: nil

  # The questions of the newest questions that a run of the current take in wrote or
  # reopened last, in their order, each numbered by its place in that order (the
  # moduledoc).
  defp questions_view(ctx) do
    numbers = shown_numbers(ctx)
    given = for %{kind: :answer} = entry <- ctx.given, do: entry

    for %{"id" => id} = question <- (ctx.questions || %{})["questions"] || [],
        current_take_in?(question, ctx) do
      %{options: options} = Proposal.question(question)
      run = question_run(question, ctx)
      history = question["history"] || []
      moves = Enum.filter(given, &(&1.id == id))

      %{
        id: id,
        number: numbers[id],
        text: question["question"],
        context: question["context"],
        about: about(question["about"]),
        options: options,
        state: question_state(question["state"]),
        asked_run: get_in(question, ["asked", "run"]),
        run: run && run.number,
        run_attempt: run && run.attempt,
        run_workspace_id: run && run.workspace_id,
        run_target_id: run && run.target_id,
        stage_id: run && run.stage_id,
        answer: given_answer(question["answer"], Enum.at(moves, length(history)), options),
        history:
          for {entry, n} <- Enum.with_index(history) do
            move = Enum.at(moves, n)
            given_answer(entry, move, as_answered(question, move).options)
          end,
        follows: for(other <- question["follows"] || [], n = numbers[other], do: n),
        decision: decision(question["decision"])
      }
    end
  end

  # A question's `about`, the map the document has, nil for any other value.
  defp about(%{} = about), do: about
  defp about(_about), do: nil

  # A run's decision on a question, as the page shows it; nil for none. `changed` is the
  # kind of change the decision records to something a person approved or answered, its
  # `changed` as written, such as `criterion`; nil for none and for a value that is no
  # text. No reader switches on the kind.
  defp decision(%{"option" => option, "reason" => reason} = decision) do
    %{
      option: option,
      reason: reason,
      run: decision["run"],
      at: time(decision["at"]),
      changed: changed(decision["changed"])
    }
  end

  defp decision(_none), do: nil

  defp changed(kind) when is_binary(kind) and kind != "", do: kind
  defp changed(_other), do: nil

  # The number of each question of the current take in (`current_take_in?/2`), by its id:
  # its place from 1 in the order the questions were asked, the document's order
  # (`Apiary.Explore.Questions.check_run/3` keeps it). Every frame of the page shows a
  # question with this one number, whatever its state.
  defp shown_numbers(ctx) do
    ((ctx.questions || %{})["questions"] || [])
    |> Enum.filter(&(match?(%{"id" => _id}, &1) and current_take_in?(&1, ctx)))
    |> Enum.with_index(1)
    |> Map.new(fn {%{"id" => id}, n} -> {id, n} end)
  end

  # Whether a run of the current take in wrote the question (`asked.run`) or reopened it
  # last (the `reopened.run` of the last entry of its `history` that has one), the rule of
  # `Apiary.Explore.Questions.open_in_take_in/2` for any state. The questions document of
  # a work item spans its take ins.
  defp current_take_in?(question, ctx) do
    MapSet.member?(ctx.current_runs, get_in(question, ["asked", "run"])) or
      MapSet.member?(ctx.current_runs, reopened_run(question))
  end

  # The run of the current take in that reopened the question last, else the run that wrote
  # it, as `%{number:, workspace_id:, target_id:, stage_id:, attempt:}`, `attempt` its
  # attempt in the take in: the stage and the run the page shows for the question are this
  # pair. nil for a run the page has no step for. A run with no stage has a nil `stage_id`,
  # and one with no target a nil `target_id`.
  defp question_run(question, ctx) do
    reopened = reopened_run(question)

    number =
      if MapSet.member?(ctx.current_runs, reopened),
        do: reopened,
        else: get_in(question, ["asked", "run"])

    case Map.get(ctx.by_number, number) do
      %{attempt: attempt, dispatch_run: queued} ->
        queued
        |> Map.take([:workspace_id, :target_id, :stage_id])
        |> Map.merge(%{number: number, attempt: attempt})

      _none ->
        nil
    end
  end

  # The registered runs' numbers of the steps of the current take in, without the runs a
  # member cancelled, as the stage counts them
  # (`Apiary.Explore.Questions.counted_take_in_runs/2`): a question a cancelled run asked
  # is not one of the take in's open questions.
  defp current_runs(%WorkItem{id: id, take_in: take_in}, current) when is_integer(take_in) do
    counted = Questions.counted_take_in_runs(id, take_in)
    for %{run: %{number: n}} <- current, MapSet.member?(counted, n), into: MapSet.new(), do: n
  end

  defp current_runs(_work_item, current),
    do: for(%{run: %{number: n}} <- current, into: MapSet.new(), do: n)

  # The `reopened.run` of the last entry of the question's `history` that has one; nil
  # for none.
  defp reopened_run(question) do
    (question["history"] || [])
    |> Enum.reverse()
    |> Enum.find_value(&(is_map(&1) && get_in(&1, ["reopened", "run"])))
  end

  defp question_state("answered"), do: :answered
  defp question_state("decided"), do: :decided
  defp question_state("withdrawn"), do: :withdrawn
  defp question_state(_open), do: :open

  # An answer of the questions document, with who gave it by `move`, the move that wrote
  # it (`Apiary.Explore.Given`, which pairs a question's moves with its `history` and
  # then its answer by order): `by_id` nil where no move is at its place, with `by`, the
  # name in the document; `recommended` whether the option chosen is the one the run
  # recommends; `proposal` the wording that the option chosen proposes, of a changed or a
  # new entry, as the run wrote it, nil for none.
  defp given_answer(%{} = answer, move, options) do
    %{
      option: answer["option"],
      recommended: recommended?(options, answer["option"]),
      proposal: chosen_proposal(options, answer["option"]),
      note: answer["note"],
      by_id: move && move.by_id,
      by: get_in(answer, ["by", "name"]),
      at: (move && move.at) || time(answer["at"])
    }
  end

  defp given_answer(_none, _move, _options), do: nil

  defp recommended?(options, title),
    do: Enum.any?(options, &(&1.title == title and &1[:recommended] == true))

  defp chosen_proposal(options, title) do
    Enum.find_value(options, fn
      %{title: ^title, proposal: proposal} when is_binary(proposal) -> proposal
      _other -> nil
    end)
  end

  defp second(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp time(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _offset} -> at
      _invalid -> nil
    end
  end

  defp time(_at), do: nil

  # The review comments of take in `take_in`, oldest first, each with its replies (the
  # moduledoc).
  defp review_comments(ctx, take_in) do
    written = for %{kind: :comment, id: id} = given <- ctx.given, into: %{}, do: {id, given}
    replies = for %{kind: :reply} = given <- ctx.given, do: given
    numbers = shown_numbers(ctx)

    for %{"on" => on} = comment <- ReviewComments.entries(ctx.review_comments),
        {type, name, version, run} <- [on_parts(on)],
        %{take_in: ^take_in} = given <- [Map.get(written, comment["id"])] do
      shown =
        (comment["replies"] || [])
        |> Enum.with_index(1)
        |> Enum.map(fn {reply, position} ->
          reply_view(reply, {{type, name}, comment["id"], position}, replies, ctx)
        end)

      open? = comment["state"] != "closed"

      %{
        id: comment["id"],
        on: on,
        artifact: type,
        name: name,
        text: comment["text"],
        by_id: given.by_id,
        at: given.at,
        version: version,
        run: run,
        attempt: run_attempt(ctx, run),
        stage_id: run_stage(ctx, run),
        state: if(open?, do: :open, else: :closed),
        reopened: open? and Enum.any?(shown, &is_integer(&1.run)),
        replies: Enum.map(shown, &Map.put(&1, :question_number, numbers[&1.question]))
      }
    end
  end

  # The stage the run `number` ran at, nil for none.
  defp run_stage(ctx, number) do
    case number && Map.get(ctx.by_number, number) do
      %{dispatch_run: %{stage_id: stage_id}} -> stage_id
      _none -> nil
    end
  end

  # The attempt of the run `number` in its take in, nil for none.
  defp run_attempt(ctx, number) do
    case number && Map.get(ctx.by_number, number) do
      %{attempt: attempt} -> attempt
      _none -> nil
    end
  end

  # What a review comment is on: `{type, name, version, nil}` for one output, with its
  # artifact's name, `{nil, nil, nil, run}` for the round of the run `run`.
  defp on_parts(%{"run" => run}), do: {nil, nil, nil, run}

  defp on_parts(on) do
    {type, name, version} = ReviewComments.output(on)
    {type, name, version, nil}
  end

  # A reply to a review comment: a run's, with its outcome and the version of the
  # comment's output that run stood at; a member's, with who wrote it and the version of
  # that output the take in's latest run stood at then, by the move that wrote that reply
  # of that review comment (`at`, the output, the review comment's id and the reply's
  # position from 1), with its text and time.
  defp reply_view(%{"by" => %{"run" => number}} = reply, {output, _id, _position}, _replies, ctx) do
    %{
      run: number,
      by_id: nil,
      text: reply["text"],
      at: time(reply["at"]),
      outcome: outcome(reply["outcome"]),
      question: reply["question"],
      version: (step = Map.get(ctx.by_number, number)) && version(step, ctx, output)
    }
  end

  defp reply_view(reply, {output, id, position}, replies, ctx) do
    move =
      Enum.find(
        replies,
        &(&1.id == id and Map.get(ctx.reply_positions, &1.event_id) == position and
            &1.text == reply["text"] and second(&1.at) == reply["at"])
      )

    step = move && Enum.find(ctx.current, &(&1.attempt == move.attempt))

    %{
      run: nil,
      by_id: move && move.by_id,
      text: reply["text"],
      at: (move && move.at) || time(reply["at"]),
      outcome: nil,
      question: nil,
      version: step && version(step, ctx, output)
    }
  end

  defp outcome("changed"), do: :changed
  defp outcome("answered"), do: :answered
  defp outcome("declined"), do: :declined
  defp outcome("asked"), do: :asked
  defp outcome(_none), do: nil

  # What the pages read besides the runs: what members gave (`Apiary.Explore.Given`), the
  # position of the reply each move of a reply wrote, by the move's event, the runs a send
  # of the review comments was made at, by take in and attempt, each with the member who
  # sent them and how many (`sent`, from the `"review_comments"` key of the event), the newest
  # questions and review comments, the runs by their registered run's number, the steps of
  # the current take in and their registered runs' numbers (`current_runs`), and
  # `waiting`, the latest run of the current take in where its questions wait, else nil.
  # The newest questions and review comments are read once, for `given` too; `given` reads
  # an earlier version of the questions only for an answer a run reopened.
  defp context(work_item, steps, events, waiting, user) do
    {pushed, counted, markdown} = pushed(work_item.id)
    questions = Questions.newest(work_item)
    review_comments = document(ReviewComments.newest(work_item))
    current = Enum.filter(steps, &(&1.take_in == work_item.take_in))

    %{
      given:
        Given.from_events(events, document(questions), review_comments, Given.reader(work_item)),
      reply_positions:
        for(
          %{kind: :answered, id: id, data: %{"reply" => position}} <- events,
          into: %{},
          do: {id, position}
        ),
      sent:
        for(
          %{kind: :answered, data: %{"review_comments" => ids} = data} = event <- events,
          into: %{},
          do: {{data["take_in"], data["attempt"]}, {event.actor_id, length(ids)}}
        ),
      pushed: pushed,
      counted: counted,
      markdown: markdown,
      questions: document(questions),
      questions_version: number(questions),
      review_comments: review_comments,
      by_number: for(%{run: %{number: n}} = step <- steps, into: %{}, do: {n, step}),
      current: current,
      current_runs: current_runs(work_item, current),
      waiting: waiting || nil,
      # Why each paused run paused, in one read for every run of the work item. A run whose
      # provider refused every model key has a reason too (`Apiary.Dispatches.Pause`).
      pauses:
        Pause.of(
          for %{run: %{id: id} = run} <- steps,
              run.state == "paused" or StopCause.refused?(run),
              do: id
        ),
      # Each waiting run's wait on its model keys (`Apiary.Runs.Waiting.starts_all/3`), by
      # its run of the queue's id, in one read.
      starts:
        Apiary.Runs.Waiting.starts_all(
          for(%{dispatch_run: %DispatchRun{state: :waiting, id: id}} <- steps, do: id),
          DateTime.utc_now(),
          user
        ),
      stopped_by: stopped_by_all(steps),
      # The runs that stopped on a fault in Qory, which read Stopped
      # (`Apiary.Stages.StopCause.paused_all/1`), by their run of the queue's id: read only
      # where a run exited with `harness_invalid`. With them, the runs whose provider
      # refused every model key (`Apiary.Stages.StopCause.refused?/1`).
      qory_paused:
        StopCause.paused_all(
          for %{run: %Apiary.Runs.Run{exit_reason: "harness_invalid"} = run, dispatch_run: queued} <-
                steps,
              do: {run, queued}
        )
        |> MapSet.union(
          for %{run: %Apiary.Runs.Run{} = run, dispatch_run: queued} <- steps,
              StopCause.refused?(run),
              into: MapSet.new(),
              do: queued.id
        )
    }
  end

  # How each run of `steps` stopped where the run page says it in other words
  # (`Apiary.Stages.StopCause.stopped_by/2`), by its run of the queue's id: `cause`, with
  # the name of the run's `workspace` and its number as `run`, "#19". Read once for every
  # run of the work item; a run with no such cause is left out.
  defp stopped_by_all(steps) do
    pairs =
      for %{run: %Apiary.Runs.Run{} = run, dispatch_run: dispatch_run} <- steps,
          do: {run, dispatch_run}

    causes = StopCause.stopped_by_all(pairs)

    stopped =
      for {run, dispatch_run} <- pairs,
          cause = causes[dispatch_run.id],
          cause != nil,
          do: {dispatch_run, cause, Apiary.Runs.Run.number_ref(run)}

    names =
      workspace_names(
        for {dispatch_run, _cause, _run} <- stopped, uniq: true, do: dispatch_run.workspace_id
      )

    Map.new(stopped, fn {dispatch_run, cause, run} ->
      {dispatch_run.id, %{cause: cause, workspace: names[dispatch_run.workspace_id], run: run}}
    end)
  end

  defp workspace_names([]), do: %{}

  defp workspace_names(ids),
    do:
      Map.new(
        Repo.all(
          from w in Apiary.Organisations.Workspace, where: w.id in ^ids, select: {w.id, w.name}
        )
      )

  defp document({_version, document}), do: document
  defp document(nil), do: nil

  defp number({%{number: number}, _document}), do: number
  defp number(_none), do: nil

  defp adapter_failure(%{adapter_failure: nil}), do: nil

  defp adapter_failure(%{failed_adapter: adapter} = dispatch_run) do
    %{
      adapter: Apiary.Adapters.title(adapter),
      cause: dispatch_run.adapter_failure,
      call: dispatch_run.adapter_failure_call,
      code: dispatch_run.adapter_failure_code
    }
  end

  defp harness_failure(
         %{end_cause: :harness_unresolved, harness_walk: %RunHarness{} = walk} = dispatch_run
       ) do
    %{
      code: walk.failure,
      source: walk.failed_source,
      rule: walk.failure_rule,
      adapter: walk_adapter(walk),
      organisation: name(dispatch_run.organisation),
      workspace: name(dispatch_run.workspace)
    }
  end

  defp harness_failure(_dispatch_run), do: nil

  defp start_refusal(dispatch_run) do
    case Apiary.Runs.StartRefusal.of(dispatch_run) do
      :wall_required -> {:wall_required, StopCause.place(dispatch_run)}
      refusal -> refusal
    end
  end

  defp name(%{name: name}), do: name
  defp name(_not_loaded), do: nil

  # The adapter a failed walk names: its title, read from its node, else the name the walk
  # kept, for a walk that failed before walks kept the adapter's id and once the adapter's
  # row is gone.
  defp walk_adapter(%RunHarness{failed_adapter: %Node{} = adapter}),
    do: Apiary.Adapters.title(adapter)

  defp walk_adapter(%RunHarness{failure_adapter: name}), do: name

  # A run whose harness had no skill for its workflow: the workflow and where the harness
  # came from (`Apiary.Harnesses.WorkflowGap`), nil for any other run.
  defp workflow_gap(%{run: %{} = run, dispatch_run: dispatch_run}),
    do: WorkflowGap.of_run(%{reason: run.reason, dispatch_run: dispatch_run})

  defp workflow_gap(_step), do: nil

  @heard_fields [
    :id,
    :workspace_id,
    :state,
    :inserted_at,
    :last_heartbeat_at,
    :registration_interval_seconds,
    :attach_interval_seconds,
    :heartbeat_interval_seconds,
    :member_since
  ]

  # The fields `ApiaryWeb.RunComponents.quiet_for/2` reads, as the run's page has them, and
  # the run's ids: nil for a run of the queue with no registered run.
  @doc false
  def heard(nil), do: nil
  def heard(%{} = run), do: Map.take(run, @heard_fields)

  # heard_fields/0 is the fields of a run that `heard/1` takes, for a query to select.
  @doc false
  def heard_fields, do: @heard_fields

  # The run map of the run `step` (the moduledoc), with `read`, the versions of the
  # proposal read already, by number: a proposal of a version not in it is left unread.
  defp run_view(step, ctx, confirmation, work_item, read) do
    rows = answers_of(ctx, step)
    wrote = wrote(step, ctx)

    wrote_proposal =
      case Map.fetch(read, wrote) do
        {:ok, shown} -> shown
        :error -> if is_integer(wrote) and markdown?(wrote, ctx), do: unread(wrote, nil)
      end

    ended_at = Explore.ended_at(step)
    {sent_by_id, sent_count} = ctx.sent[{step.take_in, step.attempt - 1}] || {nil, nil}

    view = %{
      id: step.run && step.run.public_id,
      number: step.run && step.run.number,
      # A member's cancel (`Apiary.Runs.Cancel`): whether a member can cancel the run now,
      # and whether a member cancelled it and it has not ended, so its state reads
      # "Cancelling". The run of a member is left with its work item in place of a cancel.
      cancellable: step.run != nil and Apiary.Runs.Cancel.cancellable?(step.run),
      cancelling: step.run != nil and Apiary.Runs.Cancel.cancelling?(step.run),
      workspace_id: step.dispatch_run.workspace_id,
      stage_id: step.dispatch_run.stage_id,
      attempt: step.attempt,
      of: step.of,
      state: Explore.run_state(step),
      paused: step.run && Map.get(ctx.pauses, step.run.id),
      # Whether it stopped on a fault in Qory: stored failed, it reads Stopped.
      qory_paused: MapSet.member?(ctx.qory_paused, step.dispatch_run.id),
      # While it waits, its wait on its model keys, nil for none.
      starts: Map.get(ctx.starts, step.dispatch_run.id),
      place: step.place,
      started_at: Explore.started_at(step),
      ended_at: ended_at,
      duration_ms: ended_at && duration_ms(step, ended_at),
      outcome: step.outcome,
      end_cause: step.dispatch_run.end_cause,
      end_detail: step.dispatch_run.end_detail,
      # Whether the run has a target, which its variables' line names.
      targeted: not is_nil(step.dispatch_run.target_id),
      # The session after which a run of a stage with `shared_run: true` ended, when the
      # input of its next session could not be formed (`Apiary.Stages.ended_after_session/1`).
      ended_after_session: ended_after_session(step.dispatch_run),
      # Whether the work item was taken in from a change request, so it has no ticket.
      from_change_request: is_binary(work_item.source_change_request_id),
      # Whether it is the take in's start run (`Apiary.Stages.start_run?/1`), which is not
      # Explore's: no limit of Explore's runs stops it.
      start_run: Apiary.Stages.start_run?(step.dispatch_run),
      # For a run that ended before it started as its stage's workflows would run with
      # access levels that one run cannot have, the difference as the run's harness
      # resolves the levels (`Apiary.Stages.shared_access/1`), each workflow by its name;
      # nil for none.
      shared_access: StopCause.named_detail(shared_access(step.dispatch_run), step.dispatch_run),
      # For a run that ended before it started as its stage's model choices did not fit
      # the one run, the fault as the choices are now (`Apiary.Stages.shared_models/1`):
      # `{:model_choice_missing, workflow, runtime, provider}`, `{:too_many_providers,
      # count, providers}`, `{:session_key_missing, :machine, first}`,
      # `{:session_key_missing, :no_key, workflow, provider}` or
      # `{:session_key_missing, :other_api, workflow, api, provider, earlier}`, each
      # workflow by its name; nil for none.
      shared_models: StopCause.named_detail(shared_models(step.dispatch_run), step.dispatch_run),
      # For a run that ended as it may not write to the change request that a member named
      # for it, what its integration calls the change request
      # (`Apiary.ChangeRequests.noun/1`); nil for none.
      change_noun: change_noun(step.dispatch_run),
      # Why a build of the target's environment stopped the run: for a run held on the
      # build, which failed, the run that built (`Apiary.Stages.StopCause.build_run/2`),
      # its number and exit, with no number where none is found; for the run that built,
      # whose build failed (`Apiary.Stages.StopCause.failed_build?/2`), this run. With
      # the run's workspace and the target it runs in; nil for any other run.
      build: build(step.dispatch_run, step.run, work_item),
      # How the run stopped where the run page says it in other words
      # (`Apiary.Stages.StopCause.stopped_by/2`): `cause`, with the run's `target`, the
      # run's `workspace` and its number as `run`, "#19"; nil for any other run.
      stopped_by: stopped_by(step, ctx),
      # What the reader does about why the run stopped, where it differs by reader
      # (`Apiary.Stages.StopCause.action/4`); nil otherwise.
      action: action(step, work_item, ctx),
      # For a run that qory closed as a call to Qory Apiary failed, the line the work item
      # says (`Apiary.Stages.StopCause.text/2`); nil for any other run.
      api_failed: api_failed(step, work_item),
      adapter_failure: adapter_failure(step.dispatch_run),
      harness_failure: harness_failure(step.dispatch_run),
      # For a run its gateway refused at the start, what the refusal names
      # (`Apiary.Runs.StartRefusal.of/1`), with where its pool is for `:wall_required`;
      # nil for any other run.
      start_refusal: start_refusal(step.dispatch_run),
      workflow_gap: workflow_gap(step),
      read_needs: ReadNeeds.of_run(step.run),
      write_needs: WriteNeeds.of_run(step.run),
      heard: heard(step.run),
      proposal: nil,
      version: nil,
      questions: [],
      answered_by_id: nil,
      answered_at: nil,
      sent: sent_count != nil,
      sent_by_id: sent_by_id,
      sent_count: sent_count,
      after_answers: after_answers?(step, ctx),
      process: step.dispatch_run.list_entry_id && step.dispatch_run.workflow,
      wrote: wrote,
      wrote_proposal: wrote_proposal,
      asked: asked(step, ctx)
    }

    view =
      case {step.outcome, confirmed_result(step, confirmation)} do
        {_outcome, %{} = result} ->
          version = result["proposal_version"] || version(step, ctx)
          proposal = proposal(version, result, read, ctx)
          %{view | outcome: :proposal, place: :proposal, proposal: proposal, version: version}

        {:proposal, nil} ->
          version = version(step, ctx)
          proposal = proposal(version, step.dispatch_run.result, read, ctx)
          %{view | proposal: proposal, version: version}

        {:questions, nil} ->
          %{view | questions: questions(step, ctx, rows)}

        _other ->
          view
      end

    case rows do
      [first | _rest] -> %{view | answered_by_id: first.by_id, answered_at: first.at}
      [] -> view
    end
  end

  # Whether answers started the run `step`, by the newest run before it in its process row
  # and at its stage: a member answered at that run, or answers started that run and what
  # started it started `step` too.
  defp after_answers?(%{dispatch_run: queued} = step, ctx) do
    before =
      ctx.current
      |> Enum.filter(&(&1.take_in == step.take_in and &1.attempt < step.attempt))
      |> Enum.filter(&same_row?(&1.dispatch_run, queued))
      |> List.last()

    before != nil and before.dispatch_run.stage_id == queued.stage_id and
      (answers_of(ctx, before) != [] or
         (same_start?(before, queued) and after_answers?(before, ctx)))
  end

  # A run of a process that starts besides at take in has its `list_entry_id`.
  defp same_row?(before, queued),
    do:
      before.work_item_process_id == queued.work_item_process_id and
        before.list_entry_id == queued.list_entry_id

  # Whether what started the run `before` started `queued` too: `queued` was queued again
  # for a missing image, a pause or variables, `before` stopped at the same entry of the
  # stage's sequence, or both were queued at once, each in another target.
  defp same_start?(before, queued) do
    queued.image_requeue or queued.continues_id != nil or
      (stopped?(before) and before.dispatch_run.stage_entry == queued.stage_entry) or
      beside?(before, queued)
  end

  # A run that its agent ended with the verdict `escalate` is stored failed, and did not
  # stop.
  defp stopped?(step) do
    Explore.run_state(step) in [:failed, :lost, :cancelled] and
      not Apiary.Runs.Run.escalated_end?(step.run)
  end

  defp beside?(before, queued) do
    ended_at = Explore.ended_at(before)

    before.dispatch_run.target_id != queued.target_id and
      (is_nil(ended_at) or DateTime.after?(ended_at, queued.queued_at))
  end

  defp ended_after_session(%{end_cause: cause} = dispatch_run)
       when cause in [:ticket_gone, :inputs_invalid],
       do: Apiary.Stages.ended_after_session(dispatch_run)

  defp ended_after_session(_dispatch_run), do: nil

  defp shared_access(%{end_cause: :shared_access_differs} = dispatch_run) do
    case Apiary.Stages.shared_access(dispatch_run) do
      {:error, %{detail: detail}} -> detail
      :ok -> nil
    end
  end

  defp shared_access(_dispatch_run), do: nil

  defp shared_models(%{end_cause: cause} = dispatch_run)
       when cause in [:model_choice_missing, :too_many_providers, :session_key_missing] do
    case Apiary.Stages.shared_models(dispatch_run) do
      {:error, %{detail: detail}} -> detail
      :ok -> nil
    end
  end

  defp shared_models(_dispatch_run), do: nil

  defp change_noun(%DispatchRun{end_cause: :change_request_unwritable} = dispatch_run),
    do:
      dispatch_run
      |> Apiary.Dispatches.WritableChanges.unwritable()
      |> Apiary.ChangeRequests.noun()

  defp change_noun(_dispatch_run), do: nil

  defp build(%DispatchRun{end_cause: :build_failed} = dispatch_run, _run, work_item),
    do: build_of(StopCause.build_run(dispatch_run, work_item), dispatch_run)

  defp build(%DispatchRun{} = dispatch_run, run, _work_item) do
    if StopCause.failed_build?(run, dispatch_run),
      do: build_of(Map.take(run, [:number, :exit_state, :exit_reason]), dispatch_run)
  end

  defp stopped_by(%{dispatch_run: %{id: id} = dispatch_run}, ctx) do
    case ctx.stopped_by[id] do
      nil -> nil
      stopped -> Map.put(stopped, :target, target_path(dispatch_run))
    end
  end

  # Only a run that ended with a code that has an action, or that waited for a build that
  # failed, is read.
  defp action(%{run: run, dispatch_run: dispatch_run}, work_item, %{reader: %{} = reader}) do
    if dispatch_run.end_cause == :build_failed or
         (match?(%{exit_state: "failed", exit_reason: code} when is_binary(code), run) and
            StopCause.action_code?(run.exit_reason)),
       do: StopCause.action(run, dispatch_run, work_item, reader)
  end

  defp action(_step, _work_item, _ctx), do: nil

  defp api_failed(
         %{run: %{exit_state: "failed", exit_reason: "run_api_failed"}, dispatch_run: run},
         work_item
       ),
       do: StopCause.text(run, work_item)

  defp api_failed(_step, _work_item), do: nil

  defp build_of(build, dispatch_run),
    do:
      Map.merge(build || %{}, %{
        workspace_id: dispatch_run.workspace_id,
        target: target_path(dispatch_run)
      })

  # The path of the target the run of the queue `dispatch_run` runs in, its target loaded
  # with the steps (`Apiary.WorkItems.Explore.steps/3`); nil for none.
  defp target_path(%DispatchRun{target: %Apiary.Runs.Target{path: path}}), do: path
  defp target_path(%DispatchRun{}), do: nil

  defp confirmed_result(
         %{take_in: take_in, attempt: attempt},
         %{take_in: take_in, attempt: attempt} = confirmation
       ),
       do: confirmation.result

  defp confirmed_result(_step, _confirmation), do: nil

  # The version of `output`, the type and name of an artifact, the run `step` stands at; nil
  # for none.
  defp version(step, ctx, output \\ @proposal),
    do: version_at(step.take_in, step.attempt, ctx, output)

  # The version of `output` the run `attempt` of take in `take_in` stands at, as
  # `Apiary.WorkItems.Explore.version/4` reads it: the newest version a run of the take in
  # up to it pushed, a version that does not count left out, from `ctx.counted`
  # (`pushed/1`);
  # nil for none.
  defp version_at(take_in, attempt, ctx, output \\ @proposal),
    do: newest_at(ctx.counted, take_in, attempt, output)

  defp newest_at(pushed, take_in, attempt, output) do
    pushed
    |> Enum.filter(fn {{o, t, a}, _number} -> o == output and t == take_in and a <= attempt end)
    |> Enum.map(fn {_run, number} -> number end)
    |> Enum.max(fn -> nil end)
  end

  # The newest version of each artifact each run of the work item `id` pushed, by
  # `{{type, name}, take_in, attempt}`; the same without the runs whose versions count for
  # nothing (`Apiary.Runs.Run.versions_not_counted?/1`); and
  # whether each proposal version has Markdown, read in one query for the page.
  defp pushed(id) do
    rows =
      Repo.all(
        from v in Version,
          as: :version,
          join: a in Artifact,
          on: a.id == v.artifact_id,
          join: d in DispatchRun,
          as: :dispatch_run,
          on: d.id == v.run_id,
          where: a.work_item_id == ^id,
          where: d.work_item_id == ^id,
          select:
            {{a.type, a.name}, d.take_in, d.attempt, v.number,
             exists(
               from f in ArtifactFile,
                 where:
                   f.version_id == parent_as(:version).id and
                     like(f.content_type, "text/markdown%")
             ), exists(Apiary.Runs.Run.not_counted_dispatch_run(:dispatch_run, :id))}
      )

    newest = fn rows ->
      Enum.reduce(rows, %{}, fn {output, take_in, attempt, number, _markdown, _cancelled},
                                newest ->
        Map.update(newest, {output, take_in, attempt}, number, &max(&1, number))
      end)
    end

    {newest.(rows), newest.(Enum.reject(rows, &elem(&1, 5))),
     for(
       {@proposal, _take_in, _attempt, n, markdown, _cancelled} <- rows,
       into: %{},
       do: {n, markdown}
     )}
  end

  # The newest confirmation of each take in of the work item `id` that counts
  # (`Apiary.WorkItems.Explore.confirmation/2`), by take in, read in one query for the page.
  defp confirmations(id) do
    Repo.all(
      from [confirmation: c] in Withdrawals.confirmations(),
        where: c.work_item_id == ^id,
        order_by: c.confirmed_at
    )
    |> Map.new(&{&1.take_in, &1})
  end

  # Whether the store may have a text for version `number` of the proposal: false only for
  # a version the runs pushed with no Markdown file (`pushed/1`), which the page shows
  # with no proposal, as for a version whose text it read and found none.
  defp markdown?(number, ctx), do: Map.get(ctx.markdown, number, true)

  # A proposal left unread for its fold: version `number`, with `kept`, the `message` of
  # its result or nil.
  defp unread(number, kept), do: %{message: nil, unread: number, kept: kept}

  # The version of the proposal the run `step` pushed: its version, where the run before
  # it stood at another; nil for none.
  defp wrote(%{run: nil}, _ctx), do: nil

  defp wrote(%{attempt: attempt, take_in: take_in}, ctx) do
    before = attempt > 1 && newest_at(ctx.pushed, take_in, attempt - 1, @proposal)

    case newest_at(ctx.pushed, take_in, attempt, @proposal) do
      version when is_integer(version) and version != before -> version
      _same -> nil
    end
  end

  # How many questions of the newest questions the run `step` wrote or reopened
  # (`wrote?/2`).
  defp asked(%{run: %{number: number}}, ctx) when is_integer(number),
    do: Enum.count((ctx.questions || %{})["questions"] || [], &wrote?(&1, number))

  defp asked(_step, _ctx), do: 0

  # The proposal of a run, at `version`: that version of the work item's proposal as the
  # page shows it (`message`, its Markdown; `version_id`; `images`), else the `message` of
  # a result from before Explore's runs pushed their proposal as an artifact; nil for
  # none. A version not in `read`, the versions read already, by number, is left unread
  # (`:unread`, with the result's `message` as `:kept`), for its fold
  # (`with_proposals/2`).
  defp proposal(version, result, read, ctx) do
    kept =
      case result do
        %{"message" => message} when is_binary(message) -> message
        _none -> nil
      end

    case Map.fetch(read, version) do
      {:ok, %{message: text} = shown} when is_binary(text) ->
        shown

      {:ok, _none} ->
        %{message: kept}

      :error when is_integer(version) ->
        if markdown?(version, ctx), do: unread(version, kept), else: %{message: kept}

      :error ->
        %{message: kept}
    end
  end

  # The questions of the newest questions the run `step` wrote (`asked.run`) or reopened
  # (the `reopened.run` of any entry of its `history`), in their order, each with its
  # answer given at the run, for the Thread's `:asked`. A question that a later run
  # reopened again is in this list too.
  defp wrote_questions(%{run: %{number: number}} = step, ctx) when is_integer(number) do
    answers = Map.new(answers_of(ctx, step), &{&1.id, &1})

    ((ctx.questions || %{})["questions"] || [])
    |> Enum.filter(&wrote?(&1, number))
    |> Enum.with_index(1)
    |> Enum.map(fn {question, position} ->
      question_view(question, position, Map.get(answers, question["id"]))
    end)
  end

  defp wrote_questions(_step, _ctx), do: []

  # Whether the run numbered `number` wrote the question (`asked.run`) or reopened it
  # (`reopened_by?/2`), also where a later run reopened it again: the rule of the
  # Thread's `:asked`, of a run's `asked`, and of the questions of a run whose questions
  # do not wait. A question with a run's `decision` counts only for a run that reopened
  # it: the run that wrote it wrote the option it chose, for no member to answer.
  defp wrote?(%{"decision" => %{}} = question, number), do: reopened_by?(question, number)

  defp wrote?(question, number),
    do: get_in(question, ["asked", "run"]) == number or reopened_by?(question, number)

  # Whether an entry of the question's `history` has the `reopened.run` `number`.
  defp reopened_by?(question, number) do
    Enum.any?(question["history"] || [], fn entry ->
      is_map(entry) and get_in(entry, ["reopened", "run"]) == number
    end)
  end

  # The Thread's entry at the end of a run that waits on questions it did not write, as
  # one that waits on an earlier run's open question: `:proposed` where it wrote a
  # proposal, `:replied` where it wrote none but replied to a review comment, else
  # `:no_result`, a run without a result.
  defp without_questions(step, run, at, duration, ctx) do
    case {wrote(step, ctx), replies_by(step, ctx)} do
      {version, _replies} when is_integer(version) ->
        %{kind: :proposed, at: at, run: run, duration_ms: duration, owner_id: nil}

      {_none, replies} when replies > 0 ->
        %{kind: :replied, at: at, run: run, replies: replies, duration_ms: duration}

      _none ->
        %{
          kind: :no_result,
          at: at,
          run: run,
          outcome: :none,
          end_cause: step.dispatch_run.end_cause,
          end_detail: step.dispatch_run.end_detail,
          targeted: not is_nil(step.dispatch_run.target_id),
          wrote: nil,
          agent_not_started: agent_not_started?(step, ctx)
        }
    end
  end

  # How many replies to review comments of the newest review comments the run `step`
  # wrote, by its registered run's number (a reply's `by.run`).
  defp replies_by(%{run: %{number: number}}, ctx) when is_integer(number) do
    ctx.review_comments
    |> ReviewComments.entries()
    |> Enum.flat_map(&(&1["replies"] || []))
    |> Enum.count(&(is_map(&1) and get_in(&1, ["by", "run"]) == number))
  end

  defp replies_by(_step, _ctx), do: 0

  # The answers given at the run `step`, in the order they were given.
  defp answers_of(ctx, step) do
    for %{kind: :answer, take_in: take_in, attempt: attempt} = given <- ctx.given,
        take_in == step.take_in and attempt == step.attempt,
        do: given
  end

  # The questions of a run that asked: where its questions wait, the open questions of the
  # newest questions that a run of the current take in wrote or reopened last, in its
  # order, which `Apiary.WorkItems.Moves.answer/4` refers to by position; otherwise the
  # questions it wrote or reopened (`wrote?/2`) and those answered at it, with their
  # answers given at it.
  defp questions(step, ctx, rows) do
    answers = Map.new(rows, &{&1.id, &1})

    entries =
      if ctx.waiting && ctx.waiting.dispatch_run.id == step.dispatch_run.id do
        Questions.open_in_take_in(ctx.questions, ctx.current_runs)
      else
        number = step.run && step.run.number

        for %{"id" => id} = question <- (ctx.questions || %{})["questions"] || [],
            Map.has_key?(answers, id) or (is_integer(number) and wrote?(question, number)),
            do: question
      end

    entries
    |> Enum.with_index(1)
    |> Enum.map(fn {question, position} ->
      question_view(question, position, Map.get(answers, question["id"]))
    end)
  end

  defp question_view(question, position, given) do
    %{question: text, options: options} = as_answered(question, given)

    %{
      public_id: Integer.to_string(position),
      text: text,
      options: options,
      answer: given && given.text,
      custom: given && given.custom,
      recommended: !!given and given.custom != true and recommended?(options, given.text)
    }
  end

  # The question as the pages draw it (`Proposal.question/1`), with the text and the
  # options the member answered where `given`, the answer's entry, has them
  # (`Apiary.Explore.Given`), else those of the newest version.
  defp as_answered(_question, %{question: text} = given) when is_binary(text),
    do: Proposal.question(%{"question" => text, "options" => given.options})

  defp as_answered(question, _given), do: Proposal.question(question)

  # The stage the end of an ended work item recorded: of its latest event of the kind of
  # its state.
  defp ended_stage(work_item, events, current, confirmation) do
    case Enum.filter(events, &(&1.kind == work_item.state)) |> List.last() do
      %{kind: :undone} ->
        :explore

      %{data: %{"stage" => stage}} when stage in ["explore", "confirm", "shape"] ->
        String.to_existing_atom(stage)

      _none ->
        Explore.stage(Explore.status(current, not is_nil(confirmation)))
    end
  end

  # The reason the instance gave for closing an ended work item: of its latest `:closed`
  # event, for a closed one.
  defp ended_reason(%WorkItem{state: :closed}, events) do
    case Enum.filter(events, &(&1.kind == :closed)) |> List.last() do
      %{data: %{"reason" => reason}} when is_binary(reason) -> reason
      _none -> nil
    end
  end

  defp ended_reason(_work_item, _events), do: nil

  # Who ended an ended work item, and when: its latest event of the kind of its state;
  # nil for who where the instance closed it. An end with no event, which no move writes,
  # reads the row.
  defp ended_by_id(work_item, events) do
    case ended_event(work_item, events) do
      %{actor_id: actor_id} -> actor_id
      nil -> work_item.closed_by_id
    end
  end

  defp ended_at(work_item, events) do
    case ended_event(work_item, events) do
      %{at: at} -> at
      nil -> work_item.closed_at || work_item.updated_at
    end
  end

  defp ended_event(work_item, events),
    do: events |> Enum.filter(&(&1.kind == work_item.state)) |> List.last()

  # How the work item had ended before the take in `take_in`, from its `:taken_in` event's
  # `before`: nil for a first take in.
  defp previous(taken, take_in) do
    case List.keyfind(taken, take_in, 0) do
      {_take_in, %{data: %{"before" => %{"state" => state}}}, _end}
      when state in ["closed", "undone"] ->
        String.to_existing_atom(state)

      _first ->
        nil
    end
  end

  # The take ins before the current one, `current`: each `:taken_in` event and the end
  # that followed it, before the next take in, with its runs as the current take in's are
  # drawn, each read with that take in's confirmation, from `confirmations`
  # (`confirmations/1`); with `read`, the versions of the proposal read already, by number.
  defp earlier_take_ins(work_item, taken, by_take_in, ctx, {current, confirmations}, read) do
    for {take_in, taken_in, ended} <- taken, take_in < current do
      confirmation = confirmations[take_in]

      %{
        take_in: take_in,
        taken_in_by_id: taken_in.actor_id,
        taken_in_at: taken_in.at,
        ended: ended && ended.kind,
        ended_by_id: ended && ended.actor_id,
        ended_at: ended && ended.at,
        ended_reason: close_reason(ended),
        runs:
          Enum.map(
            Map.get(by_take_in, take_in, []),
            &run_view(&1, ctx, confirmation, work_item, read)
          )
      }
    end
  end

  defp close_reason(%{kind: :closed, data: %{"reason" => reason}}) when is_binary(reason),
    do: reason

  defp close_reason(_end), do: nil

  # Who owned the work item in each take in, by take in (the moduledoc).
  defp owners(work_item, events) do
    taken = take_ins(events)

    earlier =
      for {take_in, %{data: %{"before" => %{"owner_id" => owner_id}}}, _end} <- taken,
          take_in > 1,
          into: %{},
          do: {take_in - 1, owner_id}

    current =
      case List.keyfind(taken, work_item.take_in, 0) do
        {_take_in, %{data: %{"before" => %{}}}, %{kind: :undone}} -> nil
        _other -> work_item.owner_id
      end

    Map.put(earlier, work_item.take_in, current)
  end

  # `{take_in, taken_in_event, end_event or nil}` for each take in, in order. A
  # `:taken_in` event names its take in in its data; one that does not counts on from the
  # one before.
  defp take_ins(events) do
    {done, open} =
      Enum.reduce(events, {[], nil}, fn event, {done, open} ->
        case {event.kind, open} do
          {:taken_in, nil} ->
            {done, {take_in_of(event, done), event, nil}}

          {:taken_in, {_n, _taken, _end} = previous} ->
            {[previous | done], {take_in_of(event, [previous | done]), event, nil}}

          {kind, {n, taken, nil}} when kind in @ends ->
            {done, {n, taken, event}}

          _other ->
            {done, open}
        end
      end)

    Enum.reverse(if open, do: [open | done], else: done)
  end

  defp take_in_of(%{data: %{"take_in" => n}}, _done) when is_integer(n), do: n
  defp take_in_of(_event, [{n, _taken, _end} | _rest]), do: n + 1
  defp take_in_of(_event, []), do: 1

  ## The Thread

  # thread/2 is what happened to `work_item` at Explore, at `now` (the moduledoc).
  @doc false
  @spec thread(WorkItem.t(), DateTime.t()) :: [map]
  def thread(%WorkItem{id: id} = work_item, %DateTime{} = now) do
    steps = Explore.steps(id, :all, now)
    by_run = Map.new(steps, &{{&1.take_in, &1.attempt}, &1})
    events = Explore.events(id)
    current = Enum.filter(steps, &(&1.take_in == work_item.take_in))
    confirmed? = not is_nil(Explore.confirmation(id, work_item.take_in))

    waiting =
      (State.live?(work_item.state) and Explore.status(current, confirmed?) == :questions) &&
        List.last(current)

    ctx =
      work_item
      |> context(steps, events, waiting, nil)
      |> Map.put(:explore_id, Apiary.Stages.explore_stage_id(work_item))
      |> Map.put(:stage_names, stage_names(work_item, Enum.map(steps, & &1.dispatch_run)))

    ctx =
      Map.put(
        ctx,
        :comments,
        Map.new(Enum.group_by(steps, & &1.take_in), fn {take_in, steps} ->
          {take_in, review_comments(%{ctx | current: steps}, take_in)}
        end)
      )

    owners = owners(work_item, events)

    (event_entries(work_item, events, by_run, ctx, owners) ++
       Enum.flat_map(steps, &run_entries(&1, by_run, ctx, owners)))
    |> Enum.with_index()
    |> Enum.sort_by(fn {entry, index} -> {DateTime.to_unix(entry.at, :microsecond), index} end)
    |> Enum.map(&elem(&1, 0))
  end

  # The name of what each run of `runs` ran, by the run's id (`stage_name` of an entry's
  # run): one read of their versions, and of the workflows' names where one is a start run.
  defp stage_names(work_item, runs) do
    if Apiary.Stages.on?() do
      ids = for %{process_version_id: id, stage_id: s} <- runs, id, s, uniq: true, do: id

      versions =
        if ids == [],
          do: %{},
          else: Map.new(Repo.all(from v in Processes.Version, where: v.id in ^ids), &{&1.id, &1})

      workflows =
        if Enum.any?(runs, &Apiary.Stages.start_run?/1),
          do: Apiary.Stages.workflow_names(Repo.get!(Workspace, work_item.workspace_id)),
          else: %{}

      for run <- runs, into: %{}, do: {run.id, stage_name(run, versions, workflows)}
    else
      %{}
    end
  end

  defp stage_name(%{stage_id: nil, workflow: workflow} = run, _versions, workflows) do
    if Apiary.Stages.start_run?(run) and is_binary(workflow),
      do: Apiary.Stages.workflow_name(workflows, workflow)
  end

  defp stage_name(run, versions, _workflows) do
    version = versions[run.process_version_id]
    stage = version && Processes.run_stage(version, run.stage_id)
    stage && stage["name"]
  end

  defp event_entries(work_item, events, by_run, ctx, owners) do
    events
    |> Enum.map_reduce(0, fn event, taken ->
      case event.kind do
        :taken_in ->
          take_in = take_in_number(event, taken)

          {%{
             kind: :taken_in,
             at: event.at,
             actor_id: event.actor_id,
             take_in: take_in,
             again: take_in > 1,
             owner_id: Map.get(owners, take_in),
             first_instruction: if(take_in == work_item.take_in, do: work_item.first_instruction)
           }, take_in}

        kind ->
          {event_entry(kind, event, by_run, ctx), taken}
      end
    end)
    |> elem(0)
    |> Enum.reject(&is_nil/1)
  end

  defp take_in_number(%{data: %{"take_in" => n}}, _taken) when is_integer(n), do: n
  defp take_in_number(_event, taken), do: taken + 1

  # A send of the review comments queues a run and gives nothing to read: no entry. A
  # send that wrote a comment on the proposal too (Run another round) has its entry.
  defp event_entry(:answered, %{data: %{"review_comments" => _ids} = data}, _by_run, _ctx)
       when not is_map_key(data, "review_comment") and not is_map_key(data, "round_comments"),
       do: nil

  defp event_entry(:answered, event, by_run, ctx) do
    key = {take_in, _attempt} = {event.data["take_in"], event.data["attempt"]}
    given = Enum.filter(ctx.given, &(&1.event_id == event.id))
    reply? = is_integer(event.data["reply"])

    %{
      kind: :answered,
      at: event.at,
      actor_id: event.actor_id,
      run: run_ref(Map.get(by_run, key), key, ctx),
      questions:
        for {%{kind: :answer} = answer, position} <- Enum.with_index(given, 1) do
          %{
            public_id: Integer.to_string(position),
            text: answer.question,
            answer: answer.text,
            custom: answer.custom
          }
        end,
      reply: if(reply?, do: Enum.find_value(given, &if(&1.kind == :reply, do: &1.text))),
      comments:
        if(Enum.any?(given, &(&1.kind == :comment)),
          do:
            Enum.filter(
              Map.get(ctx.comments, take_in, []),
              &Enum.any?(given, fn one -> one.kind == :comment and one.id == &1.id end)
            ),
          else: []
        )
    }
  end

  defp event_entry(:explore_again, event, by_run, ctx) do
    key = {event.data["take_in"], event.data["attempt"]}

    %{
      kind: :explore_again,
      at: event.at,
      actor_id: event.actor_id,
      run: run_ref(Map.get(by_run, key), key, ctx)
    }
  end

  defp event_entry(:confirmed, event, _by_run, _ctx),
    do: %{
      kind: :confirmed,
      at: event.at,
      actor_id: event.actor_id,
      changed: (event.data["changed"] || []) != []
    }

  defp event_entry(:closed, event, _by_run, _ctx) do
    stage =
      case event.data["stage"] do
        stage when stage in ["explore", "confirm", "shape"] -> String.to_existing_atom(stage)
        _none -> nil
      end

    reason = if is_binary(event.data["reason"]), do: event.data["reason"]

    %{kind: :closed, at: event.at, actor_id: event.actor_id, stage: stage, reason: reason}
  end

  defp event_entry(:undone, event, _by_run, _ctx),
    do: %{kind: :undone, at: event.at, actor_id: event.actor_id}

  defp event_entry(_kind, _event, _by_run, _ctx), do: nil

  defp run_entries(step, by_run, ctx, owners) do
    run = run_ref(step, {step.take_in, step.attempt}, ctx)

    started =
      case Explore.started_at(step) do
        nil -> []
        at -> [%{kind: :started, at: at, run: run, start: start(step, by_run, ctx)}]
      end

    started ++ ended(step, run, ctx, Map.get(owners, step.take_in))
  end

  # How a run started: after a send of the review comments at the run before it (the
  # event's `"review_comments"`, which `Apiary.Runs.ListFacts` reads too), after the
  # answers to the questions of the run before it, or again; at a stage after Explore's,
  # as a first start where the run before it ran at another stage.
  defp start(%{attempt: 1}, _by_run, _ctx), do: nil

  defp start(step, by_run, ctx) do
    before = {step.take_in, step.attempt - 1}

    if later?(step, ctx) and not same_stage?(Map.get(by_run, before), step) do
      nil
    else
      start_after(before, by_run, ctx)
    end
  end

  defp start_after(before, by_run, ctx) do
    if Map.has_key?(ctx.sent, before) do
      :review_comments
    else
      case Map.get(by_run, before) do
        %{outcome: :questions} = earlier ->
          if answers_of(ctx, earlier) != [], do: :answers, else: :again

        _other ->
          :again
      end
    end
  end

  # Whether the run `step` ran at a stage after Explore's.
  defp later?(%{dispatch_run: %{stage_id: stage_id}}, ctx),
    do: is_binary(stage_id) and stage_id != ctx.explore_id

  defp same_stage?(%{dispatch_run: %{stage_id: stage_id}}, %{dispatch_run: %{stage_id: stage_id}}),
       do: true

  defp same_stage?(_before, _step), do: false

  defp ended(step, run, ctx, owner_id) do
    case Explore.ended_at(step) do
      nil ->
        []

      at ->
        step
        |> ended_entries(run, ctx, owner_id, at)
        |> Enum.flat_map(&later_entry(&1, step, ctx))
    end
  end

  # A run at a stage after Explore's that gave no result: `:asked` where it wrote
  # questions, no entry where it pushed a version of an output.
  defp later_entry(%{kind: :no_result, outcome: :none} = entry, step, ctx) do
    cond do
      not later?(step, ctx) ->
        [entry]

      (questions = wrote_questions(step, ctx)) != [] ->
        [
          %{
            kind: :asked,
            at: entry.at,
            run: entry.run,
            questions: questions,
            duration_ms: duration_ms(step, entry.at)
          }
        ]

      outputs?(step, ctx) ->
        []

      true ->
        [entry]
    end
  end

  defp later_entry(entry, _step, _ctx), do: [entry]

  # Whether the run `step` pushed a version of an output named `main`: of a type other than
  # the proposal, the questions, the verdict and the review comments.
  defp outputs?(step, ctx) do
    others = ["proposal", "questions", "verdict", ReviewComments.type_name()]

    Enum.any?(ctx.pushed, fn {{{type, name}, take_in, attempt}, _number} ->
      name == "main" and take_in == step.take_in and attempt == step.attempt and
        type not in others
    end)
  end

  defp ended_entries(step, run, ctx, owner_id, at) do
    duration = duration_ms(step, at)

    case step.place do
      :questions ->
        case wrote_questions(step, ctx) do
          [] ->
            [without_questions(step, run, at, duration, ctx)]

          questions ->
            [%{kind: :asked, at: at, run: run, questions: questions, duration_ms: duration}]
        end

      :proposal ->
        [%{kind: :proposed, at: at, run: run, duration_ms: duration, owner_id: owner_id}]

      :no_result ->
        [
          %{
            kind: :no_result,
            at: at,
            run: run,
            outcome: step.outcome,
            end_cause: step.dispatch_run.end_cause,
            end_detail: step.dispatch_run.end_detail,
            targeted: not is_nil(step.dispatch_run.target_id),
            wrote: (Explore.run_state(step) == :failed && wrote(step, ctx)) || nil,
            agent_not_started: agent_not_started?(step, ctx)
          }
        ]

      :lost ->
        [%{kind: :lost, at: at, run: run, machine_lost: machine_lost?(step, ctx)}]

      place when place in [:time_limit, :cancelled] ->
        [%{kind: place, at: at, run: run}]
    end
  end

  # Whether the run was lost because its machine stopped responding
  # (`Apiary.Stages.StopCause.stopped_by/2`).
  defp machine_lost?(%{dispatch_run: %{id: id}}, ctx),
    do: match?(%{cause: :machine_lost}, ctx.stopped_by[id])

  # Whether the run's agent did not start (`Apiary.Stages.StopCause.stopped_by/2`).
  defp agent_not_started?(%{dispatch_run: %{id: id}}, ctx),
    do: match?(%{cause: {:agent_did_not_start, _what, _place}}, ctx.stopped_by[id])

  defp duration_ms(step, ended_at) do
    case {step.run, Explore.started_at(step)} do
      {%{duration_ms: ms}, _started} when is_integer(ms) -> ms
      {_run, %DateTime{} = started} -> max(DateTime.diff(ended_at, started, :millisecond), 0)
      _none -> nil
    end
  end

  defp run_ref(%{run: run, dispatch_run: dispatch_run, attempt: attempt, of: of}, _key, ctx),
    do: %{
      id: run && run.public_id,
      number: run && run.number,
      workspace_id: dispatch_run.workspace_id,
      stage_id: dispatch_run.stage_id,
      stage_name: ctx.stage_names[dispatch_run.id],
      attempt: attempt,
      of: of
    }

  defp run_ref(nil, {_take_in, attempt}, _ctx),
    do: %{
      id: nil,
      number: nil,
      workspace_id: nil,
      stage_id: nil,
      stage_name: nil,
      attempt: attempt,
      of: nil
    }
end

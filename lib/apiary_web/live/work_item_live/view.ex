defmodule ApiaryWeb.WorkItemLive.View do
  # What the work item page draws, from what `Apiary.WorkItems` reads: the plain maps
  # `ApiaryWeb.WorkItemComponents` takes. It reads nothing but the people and the
  # workspaces of the runs, and writes nothing.
  #
  # **People.** `Apiary.WorkItems.ExploreView` names people by the ids of their accounts.
  # `people/2` looks every account of a page up, once, and `person/2` gives the
  # components' person, `%{id:, name:, email:, you:}`: a person by their short name, the
  # local part of the address of their account, and that address, whether or not they are
  # a member of the organisation, as the Work items list names people; and **Former
  # member** for a deleted account, an id no account has, and no id at all. Where no id
  # means no person (no owner, or a close by the instance), the page passes nil and asks
  # for none.
  #
  # **Runs.** A run names the workspace it was queued in, where it stays when its work
  # item moves. Its id links its page only where the reader may read the runs of that
  # workspace (`run.read`, asked with the scope's person in that workspace); elsewhere it
  # is its short id alone, and a run that ended before its handover has no id at all.
  # How long a run took is in the run pages' words (`ApiaryWeb.RunComponents`).
  #
  # **Markdown.** A run's proposal and its questions are Markdown, rendered here once for
  # what the page shows (`ApiaryWeb.WorkItemComponents.markdown/1`), as `:rendered` beside
  # the text: the newest proposal, the proposals each earlier run of this take in wrote
  # (the newest proposal's render where a run wrote that version), the proposals of the
  # runs of the earlier take ins, each where the page read its text, and every question.
  # A proposal is rendered with the image files of its version, which its Markdown may
  # show.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :verified_routes

  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.ArtifactFile

  alias ApiaryWeb.{
    ArtifactComponents,
    ArtifactLive.Markdown,
    People,
    PreparationComponents,
    RunComponents,
    RunPaths,
    WorkItemComponents
  }

  @qory [:started, :asked, :proposed, :replied, :no_result, :lost, :time_limit, :cancelled]

  ## People

  @doc false
  # people/2 is the components' person of each id of `ids`, by id, named by their account,
  # read in one query for the page.
  @spec people(Scope.t(), [Ecto.UUID.t() | nil]) :: %{Ecto.UUID.t() => map}
  def people(%Scope{} = scope, ids) do
    me = scope.user && scope.user.id

    accounts = People.accounts(ids)

    for id <- ids, is_binary(id), into: %{} do
      email = People.account(accounts, id)
      {id, %{id: id, name: People.short(email), email: email, you: id == me}}
    end
  end

  @doc false
  # person/2 is the person `id` among `people`: Former member for an id not among them,
  # and for nil.
  @spec person(map, Ecto.UUID.t() | nil) :: map
  def person(_people, nil), do: former(nil)
  def person(people, id), do: Map.get(people, id) || former(id)

  defp former(id),
    do: %{id: id, name: People.former_member(), email: People.former_member(), you: false}

  ## The page

  @doc false
  # page/5 is everything the page draws of the work item `row`: the work item map, the
  # take in's earlier runs, the earlier take ins, the newest proposal, the questions and
  # the review comments of this take in, and the Thread (`thread` of
  # `Apiary.WorkItems.thread/3`, or none), with the names its ticket has
  # (`Apiary.WorkItems.ticket_names/2`); and the people in it, for `person/2`.
  @spec page(Scope.t(), Apiary.WorkItems.WorkItem.t(), map, [map], map) :: map
  def page(%Scope{} = scope, row, explore, thread, names) do
    ctx = context(scope, row, explore, thread)
    newest = shown(explore[:proposal], ctx)
    runs = Enum.map(explore.earlier_runs, &(&1 |> run(ctx) |> earlier(newest, ctx)))

    latest =
      if explore.run,
        do: explore.run |> latest_run(explore, ctx) |> with_questions(ctx),
        else: no_run()

    %{
      work_item: work_item(row, explore, names, latest, ctx),
      earlier_runs: runs,
      earlier_take_ins: Enum.map(explore.earlier_take_ins, &take_in(&1, ctx)),
      proposal: newest,
      questions: Enum.map(explore[:questions] || [], &question(&1, ctx)),
      questions_version: explore[:questions_version],
      review_comments: Enum.map(explore[:review_comments] || [], &review_comment(&1, ctx)),
      thread: thread(thread, row, names, ctx),
      people: ctx.people
    }
  end

  @doc false
  # shown_outputs/3 is `reads`, a stage's outputs by key, with the Markdown of each output
  # that `Apiary.WorkItems.ExploreView.output/4` read and none rendered yet (a map with no
  # `:rendered`) rendered as a proposal's is (`shown/2`), for work item `number`; the
  # targets that their texts name are read once for them all. Any other value stays.
  @spec shown_outputs(Scope.t(), pos_integer, map) :: map
  def shown_outputs(%Scope{} = scope, number, reads) do
    fresh = for {key, %{} = read} <- reads, not Map.has_key?(read, :rendered), do: {key, read}

    ctx = %{
      scope: scope,
      number: number,
      images?: ApiaryWeb.Features.visible?(scope, :workflow_model),
      targets: Markdown.targets(scope, for({_key, read} <- fresh, do: read[:message]))
    }

    Enum.reduce(fresh, reads, fn {key, read}, reads -> Map.put(reads, key, shown(read, ctx)) end)
  end

  # A proposal as the page shows it: its Markdown rendered with the image files of its
  # version, each a filename and the file's download address
  # (`ApiaryWeb.ArtifactComponents.file_path/4`), for the Markdown's image references,
  # and with the name of each target whose id it names (`ctx.targets`).
  # For a reader not shown the feature `workflow_model`, whose artifact pages serve the
  # files, the images are nil, so each image shows as “Image: <alt>”, with no link.
  defp shown(%{} = proposal, ctx) do
    images =
      case proposal do
        _any when not ctx.images? ->
          nil

        %{version_id: version_id, images: filenames} when is_binary(version_id) ->
          for filename <- filenames,
              do:
                {filename,
                 ArtifactComponents.file_path(ctx.scope, ctx.number, version_id, %ArtifactFile{
                   filename: filename
                 })}

        _kept ->
          nil
      end

    Map.put(
      proposal,
      :rendered,
      WorkItemComponents.markdown(
        proposal[:message],
        WorkItemComponents.image_files(images),
        ctx.targets
      )
    )
  end

  defp shown(_none, _ctx), do: nil

  # A question of the newest questions, with its context rendered, each answer's person and
  # the path of the page of the run that asked it, nil where the reader may not read it
  # (`ApiaryWeb.RunPaths.run_path/2`).
  defp question(question, ctx) do
    %{
      question
      | answer: answer(question.answer, ctx),
        history: Enum.map(question.history, &answer(&1, ctx))
    }
    |> Map.put(:rendered, WorkItemComponents.markdown(question.context, nil, ctx.targets))
    |> Map.put(
      :run_path,
      RunPaths.run_path(ctx, %{number: question.run, workspace_id: question.run_workspace_id})
    )
  end

  defp answer(nil, _ctx), do: nil

  defp answer(answer, ctx),
    do: answer |> Map.put(:by, given_by(answer.by_id, answer.by, ctx)) |> Map.delete(:by_id)

  # Who gave an answer or a reply: the person of its move, else the name in the
  # document.
  defp given_by(id, _name, ctx) when is_binary(id), do: person(ctx.people, id)

  defp given_by(_id, name, _ctx) when is_binary(name),
    do: %{id: nil, name: name, email: name, you: false}

  defp given_by(_id, _name, _ctx), do: former(nil)

  defp review_comment(comment, ctx) do
    comment
    |> Map.put(:by, person(ctx.people, comment.by_id))
    |> Map.put(:replies, Enum.map(comment.replies, &reply(&1, ctx)))
    |> Map.delete(:by_id)
  end

  # A run's reply, Markdown as a proposal is, with its text rendered.
  defp reply(%{run: number} = reply, ctx) when is_integer(number) do
    reply
    |> Map.put(:rendered, WorkItemComponents.markdown(reply.text, nil, ctx.targets, :text))
    |> Map.delete(:by_id)
  end

  defp reply(reply, ctx),
    do: reply |> Map.put(:by, given_by(reply.by_id, nil, ctx)) |> Map.delete(:by_id)

  # An earlier run of this take in: its questions, and the proposal it wrote, which its
  # fold in the history shows (`shown/2`); where it wrote the newest proposal's version,
  # the newest proposal as rendered.
  defp earlier(run, newest, ctx) do
    run = with_questions(run, ctx)

    case {run, newest} do
      {%{wrote_proposal: %{}, wrote: version}, %{version: version}} ->
        %{run | wrote_proposal: newest}

      {%{wrote_proposal: %{} = proposal}, _newest} ->
        %{run | wrote_proposal: shown(proposal, ctx)}

      _none ->
        run
    end
  end

  # A run of an earlier take in: its questions and its proposal, which its fold shows.
  defp taken_run(run, ctx) do
    case with_questions(run, ctx) do
      %{proposal: %{} = proposal} = run -> %{run | proposal: shown(proposal, ctx)}
      run -> run
    end
  end

  # A run with its questions rendered.
  defp with_questions(run, ctx),
    do: Map.update(run, :questions, [], &rendered_questions(&1, ctx))

  defp rendered_questions(questions, ctx) when is_list(questions),
    do:
      Enum.map(
        questions,
        &Map.put(&1, :rendered, WorkItemComponents.markdown(&1.text, nil, ctx.targets))
      )

  defp rendered_questions(_none, _ctx), do: []

  defp context(scope, row, explore, thread) do
    take_ins = explore.earlier_take_ins

    all_runs =
      Enum.flat_map(take_ins, & &1.runs) ++ explore.earlier_runs ++ List.wrap(explore.run)

    ids =
      [row.owner_id, row.taken_in_by_id, explore.ended_by_id, explore.confirmed_by_id] ++
        explore.answers_by_ids ++
        Enum.map(all_runs, & &1.answered_by_id) ++
        Enum.map(all_runs, & &1[:sent_by_id]) ++
        Enum.flat_map(take_ins, &[&1.taken_in_by_id, &1.ended_by_id]) ++
        given_ids(explore) ++
        Enum.flat_map(thread, &[&1[:actor_id], &1[:owner_id] | comment_ids(&1[:comments] || [])]) ++
        ApiaryWeb.WorkItemLive.Comments.people_ids(thread) ++
        [scope.user && scope.user.id]

    workspace_ids =
      Enum.map(all_runs, & &1.workspace_id) ++
        for(%{run: %{workspace_id: id}} <- thread, do: id) ++
        for(question <- explore[:questions] || [], do: question.run_workspace_id)

    %{
      scope: scope,
      explore_stage: if(Enum.any?(all_runs, &staged?/1), do: Apiary.Stages.explore_stage_id(row)),
      number: row.number,
      images?: ApiaryWeb.Features.visible?(scope, :workflow_model),
      people: people(scope, ids),
      readable: RunPaths.readable(scope, workspace_ids),
      targets: Markdown.targets(scope, texts(explore, all_runs, thread))
    }
  end

  # The Markdown texts the page renders: the proposals, the questions' texts and contexts,
  # of the take in, its runs, the earlier take ins' runs and the Thread, and the runs'
  # replies to the review comments.
  defp texts(explore, runs, thread) do
    questions =
      Enum.flat_map(runs, &List.wrap(&1[:questions])) ++
        Enum.flat_map(thread, &List.wrap(&1[:questions]))

    [
      message(explore[:proposal])
      | for(question <- explore[:questions] || [], do: question.context)
    ] ++
      Enum.flat_map(runs, &[message(&1[:wrote_proposal]), message(&1[:proposal])]) ++
      for(%{} = question <- questions, do: question[:text]) ++
      for(
        comment <- explore[:review_comments] || [],
        %{run: number} = reply when is_integer(number) <- comment.replies,
        do: reply.text
      )
  end

  defp message(%{} = proposal), do: proposal[:message]
  defp message(_none), do: nil

  # The people who answered the questions and wrote the review comments and their
  # replies.
  defp given_ids(explore) do
    answers =
      for question <- explore[:questions] || [],
          answer <- [question.answer | question.history],
          answer != nil,
          do: answer.by_id

    answers ++ comment_ids(explore[:review_comments] || [])
  end

  defp comment_ids(comments) do
    for comment <- comments,
        id <- [comment.by_id | Enum.map(comment.replies, & &1.by_id)],
        do: id
  end

  defp work_item(row, explore, names, latest, ctx) do
    %{
      number: row.number,
      title: row.title,
      test: row.test,
      from_change_request: is_binary(row.source_change_request_id),
      key: names[:key],
      url: row.url,
      repository: names[:collection_title] || row.collection_title,
      status: explore.status,
      stage: explore.stage,
      owner: row.owner_id && person(ctx.people, row.owner_id),
      ended_by: ended_by(explore.status, explore.ended_by_id, ctx),
      ended_at: explore.ended_at,
      ended_reason: reason(explore.ended_reason),
      updated_at: row.updated_at,
      taken_in_by: person(ctx.people, row.taken_in_by_id),
      taken_in_at: row.taken_in_at,
      first_instruction: first_instruction(row, row.first_instruction),
      runs: runs_summary(explore, ctx),
      run: latest,
      answer_attempt: explore[:answer_attempt],
      confirmed_by: explore.confirmed_at && person(ctx.people, explore.confirmed_by_id),
      confirmed_at: explore.confirmed_at
    }
  end

  # A test work item's run takes its line, its title, as its instruction
  # (`Apiary.Dispatches.Inputs`), so the line is its first instruction.
  defp first_instruction(%{test: true, title: line}, _instruction), do: line
  defp first_instruction(_row, instruction), do: instruction

  # Who ended it: none for a live work item, and none where the instance closed it.
  defp ended_by(status, by_id, ctx) do
    cond do
      status not in [:closed, :undone] -> nil
      status == :closed and is_nil(by_id) -> nil
      true -> person(ctx.people, by_id)
    end
  end

  # The reason the instance gave for a close, as the components name it: one they have
  # words for, or none.
  defp reason("adapter_removed"), do: :adapter_removed
  defp reason("last_stage_done"), do: :last_stage_done
  defp reason("ticket_closed"), do: :ticket_closed
  defp reason(_other), do: nil

  # Details' runs: those of the current take in, as the fold of the runs counts them, the
  # latest of them, how many are running, and whether the latest waits for a machine
  # (`queued`: no state yet or `:pending`, as `run_line` shows it). Nil until one is handed
  # over, where Details has None yet or the queued run's line. Attempts start at 1 in each
  # take in, so a count across take ins would not match the attempt shown beside it.
  defp runs_summary(explore, ctx) do
    runs = explore.earlier_runs ++ List.wrap(explore.run)

    if Enum.any?(runs, &is_binary(&1.id)) do
      latest = List.last(runs)

      %{
        latest: %{
          id: latest.id,
          number: latest.number,
          attempt: latest.attempt,
          path: RunPaths.run_path(ctx, latest)
        },
        count: length(runs),
        running: Enum.count(runs, &(&1.state == :running)),
        queued: latest.state in [nil, :pending]
      }
    end
  end

  defp latest_run(run, explore, ctx) do
    run
    |> run(ctx)
    |> Map.put(:answers_by, Enum.map(explore.answers_by_ids, &person(ctx.people, &1)))
    |> Map.put(:sent_by, if(run[:sent] == true, do: person(ctx.people, run[:sent_by_id])))
  end

  # The take in's first run before it exists, as Explore stands then (queued): its place,
  # of the most a take in has, and nothing it gave.
  defp no_run do
    %{
      id: nil,
      number: nil,
      path: nil,
      workspace_id: nil,
      attempt: 1,
      of: Apiary.Dispatches.of(),
      state: nil,
      place: :queued,
      started_at: nil,
      ended_at: nil,
      duration_ms: nil,
      duration: nil,
      outcome: nil,
      end_cause: nil,
      end_detail: nil,
      proposal: nil,
      version: nil,
      questions: [],
      answered_by: nil,
      answered_at: nil,
      answers_by: [],
      wrote: nil,
      wrote_proposal: nil,
      asked: 0
    }
  end

  defp run(run, ctx) do
    Map.merge(run, %{
      path: RunPaths.run_path(ctx, run),
      paused_path: run[:paused] && RunPaths.run_path(ctx, run.paused),
      # When it starts while it waits on its model keys, the key's name a link to its page;
      # the line that asks for variables, the target's name a link to its Variables tab.
      starts_words:
        PreparationComponents.starts_words(
          run[:starts],
          ctx.scope.organisation,
          ctx.scope.workspace
        ),
      build: run[:build] && Map.put(run.build, :path, RunPaths.run_path(ctx, run.build)),
      other_stage: other_stage?(run, ctx),
      liveness: liveness_of(run[:heard]),
      duration: run.duration_ms && RunComponents.format_duration_ms(run.duration_ms),
      answered_by: run.answered_at && person(ctx.people, run.answered_by_id),
      answers_by: []
    })
  end

  # The fields to follow of a registered run, of any stage, that is running or about to
  # run; nil for any other run.
  @doc false
  def live_heard(%{heard: %{state: state} = heard}) when state in ["pending", "running"],
    do: heard

  def live_heard(_run), do: nil

  # A registered running run's state on its page, from the fields of
  # `Apiary.WorkItems.ExploreView.heard/1`: `:quiet` by the rule of
  # `ApiaryWeb.RunComponents.quiet_for/2`, else `:alive`. Nil for any other run.
  @doc false
  def liveness_of(%{state: "running"} = heard),
    do: if(RunComponents.quiet_for(heard), do: :quiet, else: :alive)

  def liveness_of(_heard), do: nil

  # Whether the run ran at another stage than Explore: any stage, for a process with no
  # Explore stage (`explore_stage` nil). `Apiary.WorkItems.Explore.steps/3` reads every run
  # of the take in, and Explore's tab shows only Explore's.
  defp other_stage?(%{stage_id: stage_id} = run, %{explore_stage: explore_stage}),
    do: staged?(run) and stage_id != explore_stage

  defp other_stage?(_run, _ctx), do: false

  # Whether the run has a stage id. `other_stage?/2` reads Explore's stage only for such a
  # run, and `context/4` reads that stage from the version the work item is in.
  defp staged?(%{stage_id: stage_id}), do: is_binary(stage_id)
  defp staged?(_run), do: false

  defp take_in(take_in, ctx) do
    %{
      take_in: take_in.take_in,
      taken_in_by: person(ctx.people, take_in.taken_in_by_id),
      taken_in_at: take_in.taken_in_at,
      ended: take_in.ended,
      ended_by: ended_by(take_in.ended, take_in.ended_by_id, ctx),
      ended_at: take_in.ended_at,
      ended_reason: reason(take_in.ended_reason),
      runs: Enum.map(take_in.runs, &(&1 |> run(ctx) |> taken_run(ctx)))
    }
  end

  ## The Thread

  # The Thread's events as `ApiaryWeb.WorkItemComponents.thread_event/1` takes them, each
  # a map of its attributes. A comment and a comment from outside stay as they are, for
  # `ApiaryWeb.WorkItemLive.Comments.comment_line/1` and `outside_line/1`.
  defp thread(entries, row, names, ctx) do
    Enum.map(entries, fn
      %{kind: kind} = comment when kind in [:comment, :outside_comment] -> comment
      entry -> event(entry, row, names, ctx)
    end)
  end

  defp event(entry, row, names, ctx) do
    base = %{kind: entry.kind, at: entry.at}

    base
    |> put_actor(entry, ctx)
    |> Map.merge(event_fields(entry, row, names, ctx))
  end

  defp put_actor(event, %{kind: kind}, _ctx) when kind in @qory, do: event
  defp put_actor(event, %{kind: :closed, actor_id: nil}, _ctx), do: Map.put(event, :actor, nil)

  defp put_actor(event, entry, ctx),
    do: Map.put(event, :actor, person(ctx.people, entry[:actor_id]))

  defp event_fields(%{kind: :taken_in} = entry, row, names, ctx) do
    %{
      key: names[:key],
      url: row.url,
      test: row.test,
      again: entry.again,
      owner: entry.owner_id && person(ctx.people, entry.owner_id),
      first_instruction: first_instruction(row, entry.first_instruction)
    }
  end

  defp event_fields(%{kind: :started} = entry, _row, _names, ctx),
    do: %{run: run_ref(entry.run, ctx), start: entry.start}

  defp event_fields(%{kind: :asked} = entry, _row, _names, ctx),
    do: %{
      run: run_ref(entry.run, ctx),
      questions: rendered_questions(entry.questions, ctx),
      duration: duration(entry.duration_ms)
    }

  defp event_fields(%{kind: :proposed} = entry, _row, _names, ctx),
    do: %{
      run: run_ref(entry.run, ctx),
      duration: duration(entry.duration_ms),
      owner: entry.owner_id && person(ctx.people, entry.owner_id)
    }

  defp event_fields(%{kind: :replied} = entry, _row, _names, ctx),
    do: %{
      run: run_ref(entry.run, ctx),
      replies: entry.replies,
      duration: duration(entry.duration_ms)
    }

  defp event_fields(%{kind: :no_result} = entry, _row, _names, ctx),
    do: %{
      run: run_ref(entry.run, ctx),
      outcome: entry.outcome,
      end_cause: entry.end_cause,
      end_detail: entry.end_detail,
      targeted: entry[:targeted] != false,
      wrote: entry[:wrote],
      agent_not_started: entry[:agent_not_started] == true
    }

  defp event_fields(%{kind: :lost} = entry, _row, _names, ctx),
    do: %{run: run_ref(entry.run, ctx), machine_lost: entry[:machine_lost] == true}

  defp event_fields(%{kind: kind} = entry, _row, _names, ctx)
       when kind in [:time_limit, :cancelled, :explore_again],
       do: %{run: run_ref(entry.run, ctx)}

  defp event_fields(%{kind: :answered} = entry, _row, _names, ctx),
    do: %{
      run: run_ref(entry.run, ctx),
      questions: rendered_questions(entry.questions, ctx),
      reply: entry.reply,
      comments: Enum.map(entry.comments, &review_comment(&1, ctx))
    }

  defp event_fields(%{kind: :confirmed} = entry, _row, _names, _ctx),
    do: %{changed: entry.changed}

  defp event_fields(%{kind: :closed} = entry, _row, _names, _ctx),
    do: %{reason: reason(entry.reason)}

  defp event_fields(_entry, _row, _names, _ctx), do: %{}

  defp run_ref(run, ctx) do
    %{
      id: run.id,
      number: run.number,
      path: RunPaths.run_path(ctx, run),
      stage_id: run[:stage_id],
      stage_name: run[:stage_name],
      attempt: run.attempt,
      of: run.of
    }
  end

  defp duration(ms) when is_integer(ms), do: RunComponents.format_duration_ms(ms)
  defp duration(_none), do: RunComponents.short_id(nil)
end

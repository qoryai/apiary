defmodule ApiaryWeb.Contract.TakeAnswer do
  @moduledoc false

  # The answer to a member's take (`take-answer.schema.json` of the member contract): the
  # work item that the person has now, its stage as the run API reads it
  # (`ApiaryWeb.Contract.RunApi.Wire.stage/3`), and its live run, or what the run waits
  # for, or the decision that the stage waits for (`ApiaryWeb.WorkItemLive.Decision`), or
  # none of them.
  #
  # A run has its documents as they were formed at the take, so each answer of one run has
  # the same. What the run did since is read now: the number its next session has, the
  # answer to its newest next-session request, and the commits it reported.

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.{MemberSessions, Repo, Stages, WorkItems}
  alias Apiary.Runs.{PushedCommit, Run}
  alias ApiaryWeb.Contract.RunApi.{Boundary, Wire}
  alias ApiaryWeb.WorkItemLive.Decision

  @spec body(MemberSessions.taken()) :: Jason.OrderedObject.t()
  def body(%{scope: scope, work_item: work_item, run: run, waits_for: waits_for}) do
    work_item = %{work_item | workspace: scope.workspace}
    dispatch_run = run && Repo.get!(DispatchRun, run.dispatch_run_id)
    decision = if is_nil(run) and is_nil(waits_for), do: Decision.read(scope, work_item)

    object(
      [
        {"version", 1},
        {"workspace", MemberSessions.workspace(scope)},
        {"work_item",
         object([
           {"id", work_item.public_id},
           {"number", work_item.number},
           {"url", WorkItems.stable_url(work_item)}
         ])},
        {"since", time(work_item.member_since)},
        {"stage", stage(work_item, dispatch_run)}
      ] ++
        if(run, do: [{"run", run(run, dispatch_run)}], else: []) ++
        if(waits_for, do: [{"waits_for", Atom.to_string(waits_for)}], else: []) ++
        if(decision, do: [{"decision", decision(decision)}], else: [])
    )
  end

  @doc false
  # A time as the contract writes it: in UTC, with whole seconds.
  @spec time(DateTime.t()) :: String.t()
  def time(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  # The stage that the run is in, or, without a run, the work item's.
  defp stage(work_item, nil) do
    status = Stages.status(work_item)
    Wire.stage(status, status && Apiary.Processes.version_for(work_item).document)
  end

  defp stage(work_item, dispatch_run) do
    work_item = Stages.at_row(Stages.at_row(work_item), dispatch_run.work_item_process_id)

    Wire.stage(
      Boundary.status(work_item, dispatch_run),
      Boundary.process_document(work_item, dispatch_run),
      Boundary.stage_id(dispatch_run)
    )
  end

  defp run(%Run{} = run, dispatch_run) do
    {newest, next} = Stages.last_report(dispatch_run) || {0, nil}

    object(
      [
        {"run_id", run.node_run_id},
        {"documents", Jason.Fragment.new(run.run_documents)},
        {"session", newest + 1}
      ] ++
        if(next, do: [{"next_session", Wire.next_session(next, run)}], else: []) ++
        [{"pushed_commits", run |> PushedCommit.of_run() |> Wire.pushed_commits()}]
    )
  end

  defp decision(decision) do
    object(
      [{"kind", Atom.to_string(decision.kind)}, {"seen", decision.seen}] ++
        some("questions", Enum.map(decision.questions, &question/1)) ++
        some("outputs", Enum.map(decision.outputs, &output/1)) ++
        some("notices", Enum.map(decision.notices, &notice/1)) ++
        some("reason", decision.reason) ++
        some("findings", Enum.map(decision.findings, &Wire.finding/1)) ++
        some("waiting_comments", Enum.map(decision.waiting_comments, &waiting_comment/1)) ++
        [{"acts", Enum.map(decision.acts, &act/1)}] ++
        some("on_page", decision.on_page)
    )
  end

  defp question(question) do
    object(
      [{"id", question.id}, {"question", question.text}] ++
        some("context", question.context) ++
        [
          {"about", question.about || %{"work_item" => true}},
          {"options", Enum.map(question.options, &option/1)}
        ] ++ some("follows", question.follows)
    )
  end

  defp option(option) do
    object(
      [{"title", option.title}, {"explanation", option.explanation}] ++
        some("recommended", option[:recommended] == true || nil) ++
        some("proposal", option[:proposal])
    )
  end

  defp output(output) do
    object(
      [{"name", output.name}, {"type", output.type}, {"title", output.title}] ++
        version(output.version) ++
        some("change", output.change && Atom.to_string(output.change)) ++
        some("mark", output.mark) ++
        some("earlier", output.earlier && object(version(output.earlier)))
    )
  end

  defp version(%{public_id: id, files: files}) do
    files = for file <- files, do: object([{"filename", file.filename}, {"size", file.size}])
    [{"version_id", id}, {"files", files}]
  end

  defp notice(notice),
    do: object([{"kind", Atom.to_string(notice.kind)}, {"text", notice.text}])

  defp waiting_comment(comment),
    do: object([{"author_name", comment.author}, {"text", comment.text}, {"url", comment.url}])

  defp act(act) do
    object(
      [{"id", act.id}, {"label", act.label}] ++
        some("starts", act.starts) ++
        [{"answers", Atom.to_string(act.answers)}, {"comment", Atom.to_string(act.comment)}]
    )
  end

  # A member that is absent where there is nothing to say.
  defp some(_name, nothing) when nothing in [nil, [], ""], do: []
  defp some(name, value), do: [{name, value}]

  defp object(pairs), do: Jason.OrderedObject.new(pairs)
end

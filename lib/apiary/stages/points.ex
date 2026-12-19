defmodule Apiary.Stages.Points do
  # Points are what an escalation asks of a person (`Apiary.Stages.Escalation`), each
  # `%{"text", "action", "question"?, "fix"?}` as `verdict.schema.json` has them, and
  # `"variables"?` on a `run_again` point of a run's verdict, the names a person adds to
  # the target's variables (`variables/1`), and
  # `"missing_type"?` on a point of a failed check (below): `text` states what is
  # wrong, and `action` is `answer`, with the id of an open question in `question`, or
  # `run_again`. A point of a run's `changes-requested` verdict may also have the action
  # `go_back`: an escalation at a return limit that lists it keeps it as the run wrote
  # it, and the page shows it as a `run_again` point. The page adds "Answer question N."
  # after an `answer` point. A `run_again` point may have `fix`, a line that the page
  # shows after its text. A run writes points in its verdict, each `text` one sentence of
  # at most 500 characters. For
  # the causes the stage runner sets itself (`round_limit`, `check_failed`, `run_stopped`,
  # `return_limit`), this module writes `run_again` points in the default locale's words
  # (`ApiaryWeb.Lingo.default_locale/0`) whatever the calling process's locale. Where a
  # fault in Qory raised the escalation (`Apiary.Stages.StopCause.paused_stage?/2`), the
  # page shows a pause line in place of its points. A stopped
  # run's point has `fix`, the stop cause's fix line, where the cause has one, and the
  # point of a return limit has `fix` with the count of returns. A `round_limit` point
  # with open blocking findings has `findings`, up to 20 of them, each
  # `%{"severity", "text"}`, its text followed by its fix where it has one; the page
  # lists them under the point's sentence, and for a reader who may not decide, adds who
  # decides. A point of
  # a failed check states the fact only, as Run <stage> again is the button under the
  # points, and has `missing_type`, the output type that the agent wrote no version of: for
  # a reader who may not decide, the page adds who decides. A round limit's point stored
  # before `findings` has the open findings in its text and the words "pick Accept as it
  # is" in its fix, `without_accept`, the fields that replace them
  # where the card shows no Accept as it is, and `open_findings`, the count of open
  # findings, with which the page writes the fix where the card shows the entry's name
  # in place of Accept as it is (`start_fix/1`). The page reads
  # `ApiaryWeb.WorkItemLive.Workflow.accept?/2` when it shows the point, not when the
  # stage escalates: a process version made current while it is escalated can change which
  # outputs are required. The page also reads the entry's name when it shows the point, so
  # a stored round limit's point contains no workflow name. A point of a question that a
  # run of a process that starts besides at take in asks names that process's workflow
  # as the workspace named it when
  # the stage escalated (`list_question/4`), as a stopped run's lines do. The point of a
  # return limit is the count of returns alone, with `return_stage`, the name of the stage
  # the return goes to, which Move back offers first. A point of a question that such a
  # run asks (`side_workflow/2`) has `side_workflow`, the id of the process it
  # is about, or true where it is about none: the page offers no
  # Accept as it is, switch or Move back where every point of the escalation has it.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  alias Apiary.Artifacts.Type
  alias ApiaryWeb.Format

  @typedoc "A point of an escalation."
  @type t :: %{
          required(String.t()) =>
            String.t() | true | pos_integer | %{String.t() => String.t()} | [map]
        }

  @typedoc "An open finding as a stop lists it: its severity and its text."
  @type finding :: %{severity: String.t(), text: String.t()}

  # The most findings whose text an escalation's points have, as many as a verdict's points.
  @max_findings 20

  # round_limit/3 is the point of a loop that ran `ran` of its `rounds` rounds, with
  # `findings`, the open blocking findings of its stage (`Apiary.Stages.Runner`): its
  # sentence has their number, and `findings` has the first @max_findings of them. A stage
  # outside a loop counts as a loop of one round. With no open finding, the point has the
  # sentence alone.
  @doc false
  @spec round_limit(pos_integer, pos_integer, [finding]) :: [t]
  def round_limit(ran, rounds, [_ | _] = findings) do
    sentence = default(fn -> open_findings(ran, rounds, length(findings)) end)
    listed = for f <- Enum.take(findings, @max_findings), do: finding(f)

    [sentence |> run_again() |> Map.put("findings", listed)]
  end

  def round_limit(ran, rounds, _findings) do
    [
      run_again(
        default(fn ->
          if ran > rounds,
            do:
              ngettext(
                "The agent used 1 review round.",
                "The agent used %{count} review rounds.",
                ran
              ),
            else:
              ngettext(
                "The agent used %{ran} of %{count} review round.",
                "The agent used %{ran} of %{count} review rounds.",
                rounds,
                ran: ran
              )
        end)
      )
    ]
  end

  defp finding(%{severity: severity, text: text}),
    do: %{"severity" => severity, "text" => text}

  # start_fix/1 is the fix of a round limit's point with `count` open findings where the
  # escalation card shows the name of an entry in place of Accept as it is, in the calling
  # process's locale. It names no button: the card's buttons say what each starts.
  @doc false
  @spec start_fix(pos_integer) :: String.t()
  def start_fix(count),
    do:
      ngettext("Read the open finding.", "Read the %{number} open findings.", count,
        number: Format.number(count)
      )

  # The sentence of the rounds that ran with `count` open blocking findings. Its count is the
  # findings', so the word for the rounds is chosen by `rounds` here. Past the limit, which
  # a round after a plain answer can reach, the sentence leaves the limit out.
  defp open_findings(ran, rounds, count) when ran > rounds,
    do:
      ngettext(
        "The agent used %{ran} review rounds, and 1 blocking finding is still open.",
        "The agent used %{ran} review rounds, and %{number} blocking findings are still open.",
        count,
        number: Format.number(count),
        ran: ran
      )

  defp open_findings(ran, 1, count),
    do:
      ngettext(
        "The agent used %{ran} of %{limit} review round, and 1 blocking finding is still open.",
        "The agent used %{ran} of %{limit} review round, and %{number} blocking findings are still open.",
        count,
        number: Format.number(count),
        ran: ran,
        limit: 1
      )

  defp open_findings(ran, rounds, count),
    do:
      ngettext(
        "The agent used %{ran} of %{limit} review rounds, and 1 blocking finding is still open.",
        "The agent used %{ran} of %{limit} review rounds, and %{number} blocking findings are still open.",
        count,
        number: Format.number(count),
        ran: ran,
        limit: rounds
      )

  # check_failed/2 is one point for each output type whose Exists check failed in the
  # stage named `stage`, with the type's words (`Apiary.Artifacts.Type.words/1`): "Build
  # wrote no acceptance criteria." for `acceptance-criteria`. Its `missing_type` is the
  # type, so the page can add who decides for a reader who may not decide.
  @doc false
  @spec check_failed([String.t()], String.t()) :: [t]
  def check_failed(types, stage) do
    for type <- types do
      text =
        default(fn ->
          gettext("%{stage} wrote no %{type}.", stage: stage, type: Type.words(type))
        end)

      text |> run_again() |> Map.put("missing_type", type)
    end
  end

  # return_limit/3 is the point of an entry whose run asked for changes after `returns`
  # returns of the work item to the stage `to`, where its return key allows `limit`
  # (`Apiary.Stages.Runner`): the count alone, as the card's buttons say what the member
  # can do. The count is past the limit where a later version of the process lowered the
  # limit after the returns; the sentence then leaves the limit out. `return_stage` is
  # `to`, so the page can offer it first in Move back.
  @doc false
  @spec return_limit(pos_integer, pos_integer, String.t()) :: [t]
  def return_limit(returns, limit, to) do
    default(fn ->
      if returns > limit,
        do: ngettext("Went back %{count} time.", "Went back %{count} times.", returns),
        else:
          ngettext(
            "Went back %{count} time, the limit.",
            "Went back %{count} times, the limit.",
            returns
          )
    end)
    |> run_again()
    |> Map.put("return_stage", to)
    |> List.wrap()
  end

  # findings/1 is one point for each of the first @max_findings of `findings`, the open
  # blocking findings of a stage at its return limit, each with its `severity`.
  @doc false
  @spec findings([finding]) :: [t]
  def findings(findings),
    do:
      for(
        %{severity: severity, text: text} <- Enum.take(findings, @max_findings),
        do: text |> run_again() |> Map.put("severity", severity)
      )

  # no_verdict/0 is the point of a run outside a loop that ended with no verdict
  # (`Apiary.Stages.Runner`).
  @doc false
  @spec no_verdict() :: [t]
  def no_verdict,
    do: [run_again(default(fn -> gettext("The agent stopped before it finished.") end))]

  # stopped/1 is the point of a run that stopped, from its stop cause's parts
  # (`Apiary.Stages.StopCause.parts/3`): a whole line as it is, else `run_stopped/2`.
  @doc false
  @spec stopped({String.t(), String.t() | nil} | {:whole, String.t()}) :: [t]
  def stopped({:whole, line}) when is_binary(line), do: [run_again(line)]
  def stopped({cause, fix}), do: run_stopped(cause, fix)

  # run_stopped/2 is the point of a run that stopped, from its stop cause
  # (`Apiary.Stages.StopCause.parts/3`): the cause, and its fix in `fix` where it has one.
  @doc false
  @spec run_stopped(String.t(), String.t() | nil) :: [t]
  def run_stopped(cause, fix) when is_binary(cause) do
    point = run_again(cause)
    [if(fix, do: Map.put(point, "fix", fix), else: point)]
  end

  # list_question/5 is the points of the question that the answer order of a run asks
  # (`Apiary.Stages.Order`), one for each of `facts`, the open facts it asks about:
  # the process `entry` reached its round limit after `count`
  # sessions in a row, or no entry can run for the run's conflict with the base (`entry`
  # nil). The entry's workflow is its name in `names` (`Apiary.Stages.workflow_name/2`).
  # None has a fix: the block's another-round button names what runs.
  @doc false
  @spec list_question(map | nil, [map], non_neg_integer, %{String.t() => String.t()}) :: [t]
  def list_question(entry, facts, count, names) do
    for fact <- facts do
      default(fn -> list_text(entry, fact, count, names) end)
      |> run_again()
    end
    |> side_workflow(entry && entry["id"])
  end

  defp list_text(nil, _conflict, _count, _names),
    do: gettext("Resolve the conflicts with the base.")

  defp list_text(%{"workflow" => workflow}, %{summary: summary}, count, names)
       when is_binary(summary),
       do:
         ngettext(
           "%{summary} This is still so after %{count} round of %{workflow}.",
           "%{summary} This is still so after %{count} rounds of %{workflow}.",
           count,
           summary: summary,
           workflow: Apiary.Stages.workflow_name(names, workflow)
         )

  # The run's conflict with the base, which no record keeps.
  defp list_text(%{"workflow" => workflow}, _conflict, count, names),
    do:
      ngettext(
        "Merging the base still conflicts after %{count} round of %{workflow}.",
        "Merging the base still conflicts after %{count} rounds of %{workflow}.",
        count,
        workflow: Apiary.Stages.workflow_name(names, workflow)
      )

  # chain_limit/4 is the point of the question at a file's chain limit: the process
  # `process`, by its name, started `count` runs in a row by its results, and the next
  # start, of the process `id` by `started_by`, waits for a person. The point is a
  # question about that process (`side_workflow/2`), with `chain`, the run and
  # process the start keeps; its answer is Continue.
  @doc false
  @spec chain_limit(String.t(), pos_integer, String.t(), map) :: t
  def chain_limit(process, count, id, started_by) do
    default(fn ->
      ngettext(
        "%{process} started 1 run in a row.",
        "%{process} started %{number} runs in a row.",
        count,
        number: Format.number(count),
        process: process
      )
    end)
    |> run_again()
    |> Map.merge(%{"side_workflow" => id, "chain" => started_by})
  end

  # side_workflow/2 is `points` as points of a question that a run of a process that
  # starts besides at take in asks: each with the id of the process, or true for none, in
  # `side_workflow`.
  @doc false
  @spec side_workflow([t], String.t() | nil) :: [t]
  def side_workflow(points, entry_id),
    do: Enum.map(points, &Map.put(&1, "side_workflow", entry_id || true))

  # side_workflow?/1 is whether `points` are those of a question that a run of a process
  # that starts besides at take in asks alone: there is one, and each has `side_workflow`.
  @doc false
  @spec side_workflow?([t]) :: boolean
  def side_workflow?(points), do: points != [] and Enum.all?(points, & &1["side_workflow"])

  # variables/1 is the names a `run_again` point of a run's verdict asks a person to add
  # to the variables of the run's target, from its member `variables` alone, never from
  # its text, in the order the run wrote them: the verdict's schema checks each is a
  # variable's name, once. Nil for a point without such names.
  @doc false
  @spec variables(map) :: [String.t()] | nil
  def variables(%{"action" => "run_again", "variables" => [_ | _] = names}), do: names

  def variables(_point), do: nil

  defp run_again(text), do: %{"text" => text, "action" => "run_again"}

  defp default(fun),
    do: Gettext.with_locale(ApiaryWeb.Gettext, ApiaryWeb.Lingo.default_locale(), fun)
end

defmodule Apiary.Stages.Order do
  # Order is the answer order of a shared run as a pure function: given the open facts of a
  # work item, the processes that start besides at take in, qory's base state and the
  # sessions of the run so far, it says what the next session of the run is. It reads no database; the
  # stage runner (`Apiary.Stages`) reads the input and applies the step.
  #
  # ## The order, at each next-session answer
  #
  # After a session of the stage that stopped the stage (it failed, was cancelled, ended
  # `escalate`, or escalated the stage for another reason) or that returned the work item,
  # the caller ends the run and reads no order: its facts stay open.
  #
  #   1. The first of `entries`, in their order, with an open fact that is not handled
  #      (`{:list, entry}`). The rank passes over an entry with no workflow: the run's base
  #      merge handles its fact. While the base is red (`base_red`), it passes over each record of an `event`
  #      entry, which stays open, not handled, and counted (the round count). qory's
  #      `conflicted` is no record: its entry still runs, as the merge is made.
  #   2. The stage's planned sequence, continued (`{:stage, next_entry}`), in a run started
  #      for an entry of the stage (`started_for: :stage`). A run of a process that starts
  #      besides at take in (`started_for: :list`) runs none of it: it ends after that
  #      process's sessions. At a
  #      stage without `shared_run`, the run runs at most one entry of the stage, once;
  #      then step 2 is the end, and the stage's next entry gets a run apart.
  #   3. The end (`:end`).
  #
  # A question ends the run (`{:ask, question}`).
  #
  # A gate's Request changes makes a feedback note, which reaches step 1 as a fact.
  #
  # Of a `qory.process/v2` file, the caller passes the entries of the run's process alone;
  # a process's `then` moves a work item. A conflict in a run
  # of another process never reaches the order: it gets a run of the process that starts
  # on one (`Apiary.Stages`).
  #
  # ## Facts
  #
  #   * A fact record is handled once a session of its entry ended on a version with a result
  #     that handles it: for a `feedback` entry, `passed` or `changes-requested`; for an
  #     `event` entry, `passed`, and `changes-requested` where its process has a `then` for
  #     it, which hands on what is left. Any other `changes-requested` of an `event` entry
  #     leaves the fact open and not handled, so the entry runs again under the round count.
  #     Order does not read this from the sessions: the caller sets `handled_on` by this rule, on the records
  #     that were open when the session started. Only a new key (a new record) or a reopened
  #     record (its `handled_on` cleared) is not handled. Order never compares `handled_on`
  #     with the current draft version, so a base merge never makes a handled fact due again.
  #   * A record whose `entry_id` names none of `entries` starts nothing.
  #   * Once change requests are stored (CR-3), the caller passes only the facts of the
  #     item's own change requests: those a run opened and the one the item was taken in
  #     from (CP), and in a run that a member named a change request for, that one's. A
  #     linked change request's facts start nothing outside such a run.
  #   * qory's `conflicted` is an open `change.conflicted` fact of the run, not handled: each
  #     such request reports a merge qory made after the session that ended. No record keeps
  #     it. It ranks by the entry whose `when` is `change.conflicted`. Where no such
  #     entry can run (none in `entries`, or none with a workflow), the
  #     run ends at once with the round-limit question (`{:ask, %{entry: nil, ...}}`),
  #     before every other step, and qory aborts the merge.
  #
  # ## The round count
  #
  # The count of an entry adds 1 only when the request after a session of the entry still
  # shows the entry's fact open and not handled; any later request that shows none breaks
  # the row. The caller keeps this on the sessions of the work item's take in, `counted`:
  # at every request, before it calls `next/1`, it sets `still_open` of each entry's newest
  # one to `still_open != false and still_open?(input, entry_id)`. So the request right
  # after the session sets it, and a later request, of a later run too, can only clear it.
  # The count is then the number of the entry's newest sessions of `counted` in a row with
  # `still_open` true. `counted` starts at a person's newest act, and leaves out the
  # session of a run that ended before its next request. When step 1 picks an entry whose
  # count reached its `round_limit`, the step is the round-limit question
  # (`{:ask, %{entry: entry, ...}}`) instead of a session.
  @moduledoc false

  @typedoc """
  A process that starts besides at take in, as `Apiary.Processes.start_entries/1` gives
  it: `"id"`, `"round_limit"`, `"when"` (`%{"event" => kind}` or `%{"feedback" => "new"}`)
  and `"workflow"` where the process has them.
  """
  @type entry :: %{required(String.t()) => term()}

  @typedoc """
  An open fact of the work item: its kind, its key, when a session of its entry handled it
  (nil while not handled), and the id of the process it belongs to (nil when no
  entry names it). qory's `conflicted` has no key.
  """
  @type fact :: %{
          kind: String.t(),
          key: String.t() | nil,
          handled_on: term() | nil,
          entry_id: String.t() | nil
        }

  @typedoc "qory's merge of the base after the session that ended; nil when qory sent none."
  @type base :: :current | :merged | :conflicted | nil

  @typedoc """
  A session of the run: what it ran for (`source`, and `list_entry_id`, the process's id,
  for a session of a run of a process that starts besides at take in).
  """
  @type session :: %{
          required(:source) => :stage | :list,
          required(:list_entry_id) => String.t() | nil,
          optional(atom()) => term()
        }

  @typedoc """
  A session that the round count reads, of a run of a process that starts besides at
  take in: its entry, and whether the requests since it still showed the entry's fact open
  and not handled.
  """
  @type counted :: %{
          required(:list_entry_id) => String.t(),
          required(:still_open) => boolean(),
          optional(atom()) => term()
        }

  @typedoc """
  What the next answer reads:

    * `facts`: the open fact records of the work item;
    * `base`: qory's `base` in the request;
    * `base_red`: whether the base is red for the run (`Apiary.Facts.Base`);
    * `entries`: the processes the run may run: of a run of a process that starts
      besides at take in, that process alone; none for any other run;
    * `started_for`: what the run was started for, an entry of the stage (`:stage`) or a
      process that starts besides at take in (`:list`);
    * `sessions`: the sessions of the run so far, in the run's order;
    * `counted`: the sessions of processes' runs that the round count reads, oldest first;
    * `next_entry`: the stage's planned next entry, or nil at the end of its sequence;
    * `shared_run`: whether the stage is marked `shared_run`.
  """
  @type input :: %{
          facts: [fact()],
          base: base(),
          base_red: boolean(),
          entries: [entry()],
          started_for: :stage | :list,
          sessions: [session()],
          counted: [counted()],
          next_entry: term() | nil,
          shared_run: boolean()
        }

  @typedoc "The next step of the run."
  @type step ::
          {:list, entry()}
          | {:stage, term()}
          | {:ask,
             %{
               entry: entry() | nil,
               facts: [fact()],
               count: non_neg_integer()
             }}
          | :end

  @conflicted "change.conflicted"

  @doc "The next step of the run, in the order above."
  @spec next(input()) :: step()
  def next(input) do
    run_facts = run_facts(input)

    case Enum.find(run_facts, &is_nil(&1.entry_id)) do
      %{} = fact ->
        {:ask, %{entry: nil, facts: [fact], count: 0}}

      nil ->
        list_step(input, run_facts) || stage_step(input)
    end
  end

  @doc """
  Whether the request shows an open fact of the entry `entry_id` that is not handled. The
  caller keeps it in `still_open` of the entry's newest counted session (see the round
  count).
  """
  @spec still_open?(input(), String.t()) :: boolean()
  def still_open?(input, entry_id),
    do: Enum.any?(open_facts(input, run_facts(input)), &(&1.entry_id == entry_id))

  @doc "The round count of the entry `entry_id` in `counted` (see the round count)."
  @spec count([counted()], String.t()) :: non_neg_integer()
  def count(counted, entry_id) do
    counted
    |> Enum.filter(&(&1.list_entry_id == entry_id))
    |> Enum.reverse()
    |> Enum.take_while(&(&1.still_open == true))
    |> length()
  end

  # Step 1: the first entry, in the order of `entries`, that runs and has an open fact not
  # handled.
  defp list_step(input, run_facts) do
    open = open_facts(%{input | facts: due(input)}, run_facts)

    Enum.find_value(input.entries, fn entry ->
      facts = Enum.filter(open, &(&1.entry_id == entry["id"]))
      if facts != [] and runs?(entry), do: session_or_ask(entry, facts, input)
    end)
  end

  # The records that a session may start for: while the base is red, none of an `event`
  # entry.
  defp due(%{base_red: true} = input) do
    held = for %{"id" => id, "when" => %{"event" => _kind}} <- input.entries, do: id
    Enum.reject(input.facts, &(&1.entry_id in held))
  end

  defp due(input), do: input.facts

  defp open_facts(input, run_facts),
    do: Enum.filter(input.facts, &(is_nil(&1.handled_on) and &1.entry_id != nil)) ++ run_facts

  defp runs?(entry), do: is_binary(entry["workflow"])

  # The entry's session, or the round-limit question once its row of sessions reached
  # `round_limit`.
  defp session_or_ask(entry, facts, input) do
    count = count(input.counted, entry["id"])

    if count >= entry["round_limit"],
      do: {:ask, %{entry: entry, facts: facts, count: count}},
      else: {:list, entry}
  end

  # Step 2: the stage's sequence goes on in a run started for it; at a stage without
  # `shared_run`, only until a stage session ran.
  defp stage_step(%{next_entry: nil}), do: :end
  defp stage_step(%{started_for: :list}), do: :end

  defp stage_step(input) do
    stage_ran? = Enum.any?(input.sessions, &(&1.source == :stage))

    if input.shared_run or not stage_ran?,
      do: {:stage, input.next_entry},
      else: :end
  end

  # qory's `conflicted`, with the entry that runs for it, or nil where none can.
  defp run_facts(%{base: :conflicted} = input) do
    entry =
      Enum.find(
        input.entries,
        &(&1["when"] == %{"event" => @conflicted} and runs?(&1))
      )

    [%{kind: @conflicted, key: nil, handled_on: nil, entry_id: entry && entry["id"]}]
  end

  defp run_facts(_base), do: []
end

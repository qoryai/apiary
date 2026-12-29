defmodule ApiaryWeb.PreparationComponents do
  @moduledoc """
  The run page's Steps tab (`docs/ui.md`, The run page): one list of the run's steps from
  its queue to the removal of its machine, from `Apiary.Runs.Preparation`, with the run's
  events under the step they happened in (`place/2`). Each step is named as an action,
  with its state, its time and how long it took:

    * Queue run, from the queue to the claim, for a run a node pool claimed, with Queued;
    * Request machine, from the claim to the starter's `dispatched`, with Machine
      requested, the pool and the machine type;
    * Start machine, from `dispatched` to the redemption of the run's code, with Machine
      started once the machine started, and the lines of the step of the kind `machine`,
      after a first line that Qory Apiary writes when the step started no later than the
      redemption, `create machine` and the seconds from `dispatched` to that step's start,
      at the time of `dispatched`. It is failed once that step failed. It has Started as
      and the machine log for an instance admin;
    * Prepare machine, the steps that ran before the first agent session
      (`step_label/1`), each with its output and the events made while it ran, as the
      connections refused while Pull the images ran;
    * Start run, the run's start, with Run started and the first Policy applied;
    * Bring the work item up to date, the host's steps before the first agent session,
      qory's merge of the base, the tests of its merge commit and the push of it, in a run
      with a `commit` or a `merge` step; a run with no agent session has them there too;
    * Start session, one per agent session (`Apiary.Runs.Preparation`), named by its
      workflow, "Start session: Build", "Start session: Build (2)" (`run_list/1`):
      Prepare the session, with Start the agent, Start the wall and any other step of the
      session, in the order they ran; Run the agent, from the session's start to its exit,
      with Started, Finished, the result and the model, then the session's events (the
      `session` slot); and Save the outputs, the artifact versions the session saved, its
      After and its push steps. In a run with a `commit` or a `merge` step, Save the
      outputs has the versions alone, and the host's steps after the session follow it in
      the order they ran: Record the changes (`commit`), Update from the base (`merge`),
      Run the checks (`after`), the steps of the kind `host`, such as a hook at the
      session's end, and the push, a failed commit or merge with its line
      (`Apiary.Runs.Preparation.after_line/1`); no merge or push step follows a failed
      commit. A prebuild from before, a run of the queue for the step `prebuild`, has in
      their place Build the image, its session, with the session's join and wall, Started,
      Finished and the session's events, and Save the outputs, its `dev.qory.run.built`
      with the image, as steps of the run (`prebuild_nodes/3`). Save the outputs is
      failed, with its cause line (`built_cause/1`), when the image was not saved: its
      report failed the check that stores it, or the run failed, was lost or was cancelled
      after the build and sent none;
    * Before the run ends, the host's steps after the last agent session, once the run
      has ended with Run ended and no session that has not started has a step; until
      then, and for a run with no Run ended, as one marked lost, they follow that
      session's Save the outputs;
    * Stop the run, the run's end, with Run ended;
    * Stop machine, last (`clean_up/3`), with Machine removed, the cause and the machine's
      time alive; for a run on a permanent machine, Machine stays registered in its place.

  Start run and Stop the run are single moments: they have a time and no duration, and
  they are green once the run started or ended, whatever its end. The steps inside a
  step show no time. A step that did not run has no row, but after a failed step: once
  the run has ended, each step after it that did not run has a grey row, Skipped; Start
  run and Stop the run, which are no steps that ran after it, keep the failure for the
  steps after them. Stop machine is not skipped when the machine was removed. A helper
  step (`Apiary.Runs.Preparation`) has no row: a `copy` step, and the join and the wall of
  a bare session. The list is not drawn when it has no row.

  The heading is "Run on" and the pool, with the run's state in the word of its badge:
  Pending, Running, Completed, Failed, Cancelled or Lost. A run no pool claimed has "Run",
  with its state.

  A step's output is its lines, each with its number and its time, at most 2,500 lines.

  A failed or running row is open when it appears, and so is Start machine while its
  `machine` step runs or once that step failed. Prepare machine is running, and open, on a
  live run until a step of an agent session begins or the preparation stops, so it shows
  no end between two steps, where no clock counts; Prepare the session is running until
  its session starts. A Start session and its Run the agent are open while the run is
  alive. Start run and Stop the run are open. The others are closed. After that, a
  person's open or close stays. The failed step that stopped the run has the cause line
  under its output and its events, which states what happened, with no advice. While the
  run is alive, a running row has a clock that ticks in the browser, and the heading has
  the run's time so far, from the first row's start; once the run has ended, the heading
  has the time from the first row's start to the end of the last row. Once a run with a
  `commit` or a `merge` step is no longer alive, a host's step around its sessions with no
  exit is cancelled, as that session's Run the agent is when the session has no exit.

  Stop machine shows what the pool's starter reported about the removal of the machine
  (`clean_up/3`): the removal's time from the run's end to a `gone` report, with the cause
  and the machine's time alive; else the state of the last report; else, once the run has
  ended and a machine existed for its dispatch, that a report is awaited for 15 minutes
  after the run ended, then that none came. The 15 minutes are counted at render, against
  the time the caller passes (`now`); the caller renders again when they pass
  (`clean_up_due/3`).

  The row of a push or an After, and its Save the outputs, open when the step fails on an
  open page, and so does the row of a commit or a merge that fails. None of them is a
  failed preparation (`Apiary.Runs.Preparation`).

  A step's name and output came from the run and are untrusted: they are interpolated,
  so they are escaped, and shown as a page shows a text an external system sent
  (`Apiary.ExternalText`). So are an artifact's type, the pool's name and the model. The
  machine log is shown to an instance admin alone, under Start machine; the caller reads
  it for an instance admin and hands it over.
  """
  use Phoenix.Component
  use Gettext, backend: ApiaryWeb.Gettext
  use ApiaryWeb, :verified_routes

  import ApiaryWeb.CoreComponents, only: [icon: 1]
  import ApiaryWeb.ExternalText, only: [external_text: 1]
  import ApiaryWeb.RichText, only: [rich: 1, rich_gettext: 2]
  import ApiaryWeb.RunComponents, only: [duration: 1, time_legend: 1]

  alias Apiary.ExternalText
  alias Apiary.Runs.Preparation
  alias ApiaryWeb.{Format, MachineTypeWords, OutputComponents, RunComponents, RunPageComponents}
  alias ApiaryWeb.VariablesWords
  alias Phoenix.LiveView.JS

  # The most of a machine log the list shows, in bytes.
  @machine_log_bytes 65_536

  # The kinds of the host's steps around the agent sessions that a run before them never
  # had: a run with one of them has those steps apart from Save the outputs (`plan/2`).
  @host_kinds ~w(commit merge)

  # The kinds of step whose row is a new row once the step failed, so that it opens on an
  # open page (`step_node/1`, `failed_outputs/1`).
  @new_row_kinds @host_kinds ++ ~w(after push)

  # How long after the run ended Stop machine waits for a report, in seconds.
  @clean_up_wait_seconds 15 * 60

  # The kinds of step that run after a session's agent and show under its Save the
  # outputs, beside its pushes: the After command. In a run with a commit or a merge they
  # are among the host's steps (`with_host_steps/1`).
  @output_kinds ~w(after)

  @typedoc """
  What the last row of the list shows: the starter's last report, `{:report, state, at}`;
  that a report is awaited until `due_at`, `{:waiting, due_at}`; that none came,
  `:no_report`; that the machine is permanent and stays registered, `:stays`.
  """
  @type clean_up ::
          {:report, :deleting | :gone | :delete_failed, DateTime.t()}
          | {:waiting, DateTime.t()}
          | :no_report
          | :stays

  @doc """
  The numbers of the failed steps whose row is a new row since they failed: those that the
  sessions' Save the outputs show, their pushes and After, and the host's steps around the
  sessions, Record the changes, Update from the base, Run the checks and their pushes.
  """
  @spec failed_outputs(Preparation.t()) :: [pos_integer]
  def failed_outputs(preparation) do
    plan = plan(preparation)
    shown = Enum.flat_map(plan.sessions, &(shown_pushes(&1, preparation) ++ &1.after))

    for %{state: "failed", kind: kind, number: number} <- plan.before ++ shown,
        kind in @new_row_kinds,
        do: number
  end

  @doc """
  Whether a preparation has a row to show: a machine, a step with a row, a push, or an
  artifact version the run pushed.
  """
  @spec shown?(Preparation.t() | nil) :: boolean
  def shown?(nil), do: false

  def shown?(preparation) do
    preparation.machine != nil or Enum.any?(preparation.steps, &(not helper?(&1))) or
      pushes(preparation) != [] or Map.get(preparation, :outputs, []) != [] or
      Map.get(preparation, :queued) != nil
  end

  @doc """
  Whether the run page shows the list: the preparation has a row to show (`shown?/1`),
  or the list has a last row (`clean_up/3`), as for a run on a permanent machine.
  """
  @spec shown?(Preparation.t() | nil, clean_up | nil) :: boolean
  def shown?(preparation, clean_up), do: shown?(preparation) or clean_up != nil

  @doc """
  How many agent sessions the list has a place for, each a Run the agent with its Start
  session (`#prepare-machine-session`, `#prepare-machine-session-2`, …): each session that
  started, in the order of the starts, and the next one, which has not, while none
  started or once it has a step, a push or an output. 0 where the preparation has no row
  to show (`shown?/1`).
  """
  @spec session_places(Preparation.t() | nil) :: non_neg_integer
  def session_places(preparation) do
    if shown?(preparation), do: length(plan(preparation).sessions), else: 0
  end

  @doc """
  Whether the list is shown (`shown?/2`) and an agent session started, so that the
  session's events are inside its Run the agent, or the Build the image of a prebuild from
  before.
  """
  @spec session_group?(Preparation.t() | nil, clean_up | nil) :: boolean
  def session_group?(preparation, clean_up),
    do: shown?(preparation, clean_up) and preparation.session_started_at != nil

  @typedoc """
  Where the list shows an event of the run: under Start run, under Stop the run, under
  the row of the run's step of that number, or under Run the agent of the agent session
  whose start has that sequence.
  """
  @type place :: :run_start | :run_stop | {:step, pos_integer} | {:session, integer}

  @doc """
  Where the list shows `row`, a row of the run's events, light (`seq`, `at`) or built
  (`sequence`, `time`); every row has one place:

    * Run started, Run refused and the first Policy applied under Start run; Run ended
      under Stop the run.
    * A row from the first agent session's start on, under its session's Run the agent,
      as `Apiary.Runs.Preparation.session_of/3` places it.
    * Any other row under the last step with a row (`steps/1`) that started before it,
      as a connection refused while Pull the images ran; under Start run when no step
      started before it.

  A row's place depends only on what happened before it, so a row that arrives later
  never moves one that is on the page. For many rows, `placer/1` reads the preparation
  once.
  """
  @spec place(Preparation.t(), map) :: place
  def place(preparation, row), do: placer(preparation).(row)

  @doc """
  `place/2` as a function of the row, with what it reads of `preparation` read once.
  """
  @spec placer(Preparation.t()) :: (map -> place)
  def placer(preparation) do
    steps = steps(preparation)
    sessions = Map.get(preparation, :sessions, [])
    unrun = Map.get(preparation, :unrun, [])
    &place_in(steps, sessions, unrun, &1)
  end

  defp place_in(steps, sessions, unrun, row) do
    seq = row[:sequence] || row[:seq]
    time = row[:time] || row[:at]
    kind = row[:kind]

    cond do
      kind in [:run_started, :run_refused] or
          (kind == :policy_applied and is_nil(row[:previous_seq])) ->
        :run_start

      kind == :run_exited ->
        :run_stop

      session = session_place(sessions, unrun, row, seq, time) ->
        {:session, session}

      true ->
        step_place(steps, seq, time)
    end
  end

  @doc """
  The run's steps that have a row in the list, so their events under them (`place/2`),
  each `%{number, sequence, at}`: the steps the list draws, as `run_list/1` does. The
  first step of the kind `machine` of a run a pool claimed is Start machine; a later
  one, a helper step and a prebuild's push have no row. `sequence` and `at` are the
  step's start, else its exit.
  """
  @spec steps(Preparation.t()) :: [map]
  def steps(preparation) do
    plan = plan(preparation)

    places =
      for place <- plan.sessions,
          step <-
            [place.join, place.wall | place.extra] ++
              shown_pushes(place, preparation) ++ place.after,
          step != nil,
          do: step

    [machine_step(preparation) | plan.machine ++ plan.before ++ places ++ plan.ending]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&%{number: &1.number, sequence: sequence(&1), at: &1.started_at || &1.exited_at})
  end

  # A session's pushes are rows of its Save the outputs; a prebuild's Save the outputs is
  # its image, with no push.
  defp shown_pushes(_place, %{prebuild: prebuild}) when prebuild not in [nil, false], do: []
  defp shown_pushes(place, _preparation), do: place.pushes

  # The agent session of a row from the first agent session's start on; nil for a row
  # before it, and for a row of a session that never ran its agent.
  defp session_place([], _unrun, _row, _seq, _time), do: nil

  defp session_place([first | _rest] = sessions, unrun, row, seq, time) do
    if after_start?(first, seq, time),
      do:
        Preparation.session_of(sessions, unrun, %{
          sequence: seq,
          session: row[:session],
          time: time
        })
  end

  defp after_start?(first, seq, _time) when is_integer(seq), do: seq >= first.sequence

  defp after_start?(first, _seq, %DateTime{} = time),
    do: DateTime.compare(time, first.started_at) != :lt

  defp after_start?(_first, _seq, _time), do: false

  # The last step that started before a row: by sequence, else, for a row with none, by
  # time; Start run when there is none.
  defp step_place(steps, seq, time) do
    before =
      cond do
        is_integer(seq) ->
          Enum.filter(steps, &(is_integer(&1.sequence) and &1.sequence < seq))

        match?(%DateTime{}, time) ->
          Enum.filter(steps, &(&1.at != nil and DateTime.compare(&1.at, time) != :gt))

        true ->
          []
      end

    case Enum.max_by(before, &{&1.sequence || 0, &1.number}, fn -> nil end) do
      nil -> :run_start
      step -> {:step, step.number}
    end
  end

  @doc """
  Whether the page stops reading a preparation at each flush: it was read once the run had
  ended, or once its session had started with no step running. A step's start or exit,
  the session's end and the run's exit still read it, once each
  (`ApiaryWeb.RunLive.Show`).
  """
  @spec settled?(Preparation.t() | nil, boolean) :: boolean
  def settled?(nil, _alive), do: false
  def settled?(%{}, false), do: true

  def settled?(%{session_started_at: at, steps: steps}, true),
    do: at != nil and not Enum.any?(steps, &(&1.state == "running"))

  @doc """
  What the last row of the list shows for `preparation` at `now` (`t:clean_up/0`), or
  nil for no row. Whether `run` is alive follows from its state; for a run no node pool
  claimed, its node, preloaded as `run.node`, shows whether it ran on a permanent machine
  (a node of kind `:node`).

    * A report of the starter is shown as soon as it exists, whether the run is alive or
      not.
    * With no report, a run that has ended and whose dispatch was handed over waits for
      one until 15 minutes after the run ended (`machine.ended_at`), and then has none.
    * A run with no dispatch, on a permanent machine, once it has ended, keeps its
      machine: the row is Machine stays registered.
    * Anything else has no row: a run that goes on with no report, a dispatch released
      before a machine existed, and a run on no permanent machine.
  """
  @spec clean_up(Preparation.t() | nil, Apiary.Runs.Run.t(), DateTime.t()) :: clean_up | nil
  def clean_up(%{machine: %{end: %{state: state, at: at}}}, _run, _now),
    do: {:report, state, at}

  def clean_up(%{machine: %{} = machine}, run, now) do
    cond do
      alive?(run) or is_nil(machine.handed_over_at) or is_nil(machine.ended_at) ->
        nil

      DateTime.compare(now, due_at(machine)) == :lt ->
        {:waiting, due_at(machine)}

      true ->
        :no_report
    end
  end

  def clean_up(%{machine: nil}, %{node: %{kind: :node}} = run, _now),
    do: if(alive?(run), do: nil, else: :stays)

  def clean_up(_preparation, _run, _now), do: nil

  @doc """
  When Stop machine of `preparation` changes from waiting for a report to no
  report, as `clean_up/3` shows it at `now`: the time, or nil when the row is not waiting.
  """
  @spec clean_up_due(Preparation.t() | nil, Apiary.Runs.Run.t(), DateTime.t()) ::
          DateTime.t() | nil
  def clean_up_due(preparation, run, now) do
    case clean_up(preparation, run, now) do
      {:waiting, due_at} -> due_at
      _other -> nil
    end
  end

  defp due_at(%{ended_at: ended_at}), do: DateTime.add(ended_at, @clean_up_wait_seconds)

  defp alive?(%{state: state}), do: state in Apiary.Runs.Run.alive_states()

  @doc """
  The list. `machine_log` is what the caller read of the machine's log: `{:ok, text,
  truncated}` for an instance admin, `:none` while no log has arrived, `{:deleted, days}`
  once a log that arrived can have been deleted (`days` is the machine logs' retention),
  `:unreadable` for one whose file cannot be read, and `:hidden` for anyone else.
  `alive` is whether the run is alive: nothing ticks once it has ended. `clean_up` is
  what Stop machine shows (`clean_up/3`), nil for no report. `session_open` is the
  `sequence` of the start of the agent session whose Start session and Run the agent
  open when they appear on a run that ended, as for a link to an event inside it; nil
  for none. `run_state` is the run's state, for the heading. On a run that is `completed`,
  the last session reads as one that succeeded if it paused, and an earlier session that
  paused for its model key reads Stopped, with why beside it; a run that is `cancelling`
  (`ApiaryWeb.RunCancelComponents.cancelling?/1`) has "Cancelling" in the heading. `wall` is whether the run
  has a wall: only then does a Start the wall that did not run have a row.
  `run_started_at` is the time of Start run, nil while the run has not started;
  `run_exited_at` the time of Stop the run, nil while it has not ended. `run_refused`
  is whether Qory Apiary refused the run (`Apiary.Runs.Run.refused?/1`): Start run
  failed, and the steps after it did not run. `workflows` is the name of the workflow of
  each agent session, by Forager's session number, and of the session that has not
  started, as `:next`: each Start session names its workflow, "Start session: Build",
  and a workflow that ran before in the run has its count, "Start session: Build (2)". A
  session with no workflow is "Start session 2", by its place.

  The `session` slot is a session's events, inside its Run the agent, called with that
  `sequence`. The `events` slot is the events of any other place (`place/2`), called
  with the place: `:run_start` under Start run, `:run_stop` under Stop the run, and
  `{:step, number}` under the row of the run's step of that number.
  """
  attr :id, :string, default: "prepare-machine"
  attr :preparation, :map, required: true
  attr :machine_log, :any, default: :hidden
  attr :alive, :boolean, required: true
  attr :clean_up, :any, default: nil
  attr :session_open, :integer, default: nil
  attr :run_state, :string, default: nil
  attr :qory_paused, :boolean, default: false
  attr :cancelling, :boolean, default: false
  attr :wall, :boolean, default: true

  attr :output_lists, :list,
    default: [],
    doc:
      "the delivered versions the run stored, one entry for each delivered type (`Apiary.OutputVersions.for_run/4`), for the output blocks under the version list of Save the outputs"

  attr :run_started_at, :any, default: nil
  attr :run_exited_at, :any, default: nil
  attr :run_refused, :boolean, default: false
  attr :workflows, :map, default: %{}
  attr :run_path, :string, default: nil, doc: "the run page's path, for a step's Show all"

  slot :session
  slot :events

  def run_list(assigns) do
    alive = assigns.alive
    preparation = assigns.preparation |> finished(assigns.run_state) |> stopped(alive)
    machine = preparation.machine
    removed = removed_row(assigns.clean_up, machine)

    shown = %{
      machine: machine,
      steps: Enum.reject(preparation.steps, &helper?/1),
      pairs: pairs(preparation, alive),
      outputs: outputs_row(preparation)
    }

    queued = Map.get(preparation, :queued)

    assigns =
      assign(assigns,
        nodes:
          if(queued,
            do: queued_nodes(queued, assigns.workflows),
            else:
              nodes(preparation, removed, alive, assigns.session_open, assigns.wall, %{
                started_at: assigns.run_started_at,
                exited_at: assigns.run_exited_at,
                refused: assigns.run_refused,
                workflows: assigns.workflows
              })
          ),
        heading:
          heading(machine, {assigns.run_state, assigns.qory_paused}, alive, assigns.cancelling),
        total:
          if(queued,
            do: %{from: queued.queued_at},
            else: run_total(shown, removed, alive)
          ),
        machine_step: machine_step(preparation),
        start_output: start_output(preparation)
      )

    ~H"""
    <section :if={@nodes != []} id={@id} class="q-prep" aria-labelledby={"#{@id}-h"}>
      <div class="q-prep-hd">
        <h2 id={"#{@id}-h"}>{@heading}</h2>
        <.duration
          :if={@total[:ms]}
          id={"#{@id}-total"}
          ms={@total.ms}
          class="q-prep-total"
        />
        <.duration
          :if={@total[:from]}
          id={"#{@id}-total"}
          elapsed_seconds={0}
          elapsed_at={@total.from}
          so_far
          class="q-prep-total"
        />
      </div>
      <.time_legend first={gettext("Time")} second={gettext("Took")} />
      <ol class="q-prep-steps">
        <li :for={node <- @nodes}>
          <.flow id={"#{@id}-#{node.key}"} node={node} alive={@alive}>
            <.events :if={node.kind != :build} lines={node.events} />
            <%!-- Run started and Policy applied under Start run, Run ended under Stop the
            run (`place/2`). --%>
            {if node.kind in [:run_start, :run_stop], do: render_slot(@events, node.kind)}
            <%!-- Why a queued run waits where a person fixes it, and who: in the fold,
                  under its events. --%>
            <div :if={node[:why] && node[:fix]}>
              <p id={"#{@id}-why"} class="q-prep-wait-cause"><.rich text={node.why} /></p>
              <p id={"#{@id}-why-fix"} class="q-prep-fix">{node.fix}</p>
            </div>
            <%= if node.kind == :start do %>
              <.output
                :if={@start_output}
                id={"#{@id}-start-machine-output"}
                output={@start_output}
                pruned_at={@preparation.log_pruned_at}
                all={all_path(@run_path, @machine_step)}
              />
              <%!-- The vendor's type of the machine, for an instance admin alone
              (`Apiary.Runs.Preparation`), labelled as the machine log is. --%>
              <dl
                :if={@preparation.machine.started_as}
                id={"#{@id}-started-as"}
                class="q-prep-facts"
              >
                <dt>{gettext("Started as (instance admins)")}</dt>
                <dd><.external_text text={@preparation.machine.started_as} /></dd>
              </dl>
              <.machine_log id={"#{@id}-machine-log"} log={@machine_log} />
              {if @machine_step, do: render_slot(@events, {:step, @machine_step.number})}
              <.cause
                :if={@preparation.stopped && @preparation.stopped.step == nil}
                id={"#{@id}-cause"}
                text={@preparation.stopped.what}
              />
              <.cause
                :if={
                  @preparation.stopped && @machine_step &&
                    @preparation.stopped.step == @machine_step.number
                }
                id={"#{@id}-cause"}
                text={stopped_line(@preparation)}
              />
            <% end %>
            <ol :if={node.children != []} class="q-prep-steps">
              <li :for={child <- node.children}>
                <.inner_step
                  id={@id}
                  node={child}
                  preparation={@preparation}
                  alive={@alive}
                  session={@session}
                  events={@events}
                  output_lists={@output_lists}
                  run_path={@run_path}
                />
              </li>
            </ol>
            <%!-- The Build the image of a prebuild from before: after its steps, its
            session's events, the session's cause line and its events, as Run the agent
            has them. --%>
            <%= if node.kind == :build do %>
              <.events lines={node.events} />
              <.cause :if={node.cause} id={"#{@id}-cause"} text={node.cause} />
              {if node.session, do: render_slot(@session, node.session.sequence)}
            <% end %>
            <%!-- The Save the outputs of a prebuild from before whose image was not saved:
            its cause line. --%>
            <.cause
              :if={node.kind == :outputs and node.cause}
              id={"#{@id}-outputs-cause"}
              text={node.cause}
            />
          </.flow>
          <%!-- Why a queued run waits, under Queue run, open or closed, where nobody
                fixes it. --%>
          <p :if={node[:why] && !node[:fix]} id={"#{@id}-why"} class="q-prep-why">
            <.rich text={node.why} />
          </p>
        </li>
      </ol>
    </section>
    """
  end

  attr :id, :string, required: true, doc: "the list's id"
  attr :node, :map, required: true
  attr :preparation, :map, required: true
  attr :alive, :boolean, required: true
  attr :session, :list, default: [], doc: "the `session` slot of `run_list/1`"
  attr :events, :list, default: [], doc: "the `events` slot of `run_list/1`"
  attr :output_lists, :list, default: [], doc: "as `run_list/1`'s"
  attr :run_path, :string, default: nil, doc: "as `run_list/1`'s"

  # A step inside a step, with no start or duration shown: a step of the run, with its
  # output, its events and its cause line; a step made of steps, as Prepare the session;
  # Run the agent, with its session's events; or a step that did not run.
  defp inner_step(%{node: %{step: %{} = step}} = assigns) do
    assigns = assign(assigns, :step, step)

    ~H"""
    <.step_row
      id={"#{@id}-#{@node.key}"}
      step={@step}
      alive={@alive}
      pruned_at={@preparation.log_pruned_at}
      open={open?(@step.state)}
      label={step_label(@step)}
      times={false}
      all={all_path(@run_path, @step)}
    >
      {render_slot(@events, {:step, @step.number})}
      <.cause
        :if={@preparation.stopped && @preparation.stopped.step == @step.number}
        id={"#{@id}-cause"}
        text={stopped_line(@preparation)}
      />
      <.cause :if={@node.cause} id={"#{@id}-#{@node.key}-cause"} text={@node.cause} />
    </.step_row>
    """
  end

  defp inner_step(assigns) do
    ~H"""
    <.flow id={"#{@id}-#{@node.key}"} node={@node} alive={@alive} times={false}>
      <.events lines={@node.events} />
      <%!-- The delivered versions the run stored, under the versions of Save the outputs. --%>
      <OutputComponents.block
        :for={{version, list} <- listed(@node.versions, @output_lists)}
        id={"#{@id}-#{@node.key}-output-#{version.public_id}"}
        row={list.rows[version.public_id]}
        type={list.type}
        names={list.names}
        titles={list.titles}
        stage_names={list.stage_names}
        qory={list.qory}
      />
      <ol :if={@node.children != []} class="q-prep-steps">
        <li :for={child <- @node.children}>
          <.inner_step
            id={@id}
            node={child}
            preparation={@preparation}
            alive={@alive}
            events={@events}
            output_lists={@output_lists}
            run_path={@run_path}
          />
        </li>
      </ol>
      {if @node.kind == :agent and @node.session != nil,
        do: render_slot(@session, @node.session.sequence)}
    </.flow>
    """
  end

  # Each of `versions` that a delivered type's entry of `lists` has a row for, with that
  # entry.
  defp listed(versions, lists) do
    for version <- versions,
        %{} = list <- [Enum.find(lists, &is_map_key(&1.rows, version.public_id))],
        do: {version, list}
  end

  # member_steps/1 is the steps of `run`, one that a member has or had in a program on their
  # computer (`Apiary.Runs.Run.member?/1`): a step for each of its `sessions`
  # (`Apiary.Stages.member_sessions/1`), by the name of its workflow, with the versions
  # (`outputs`) and the `commits` it pushed at their times, and the run's result under the
  # last. What came in a session's time is that session's.
  @doc false
  attr :run, :map, required: true
  attr :sessions, :list, required: true
  attr :outputs, :list, required: true, doc: "`outputs` of `Apiary.Runs.Preparation`"
  attr :commits, :list, required: true, doc: "`Apiary.Runs.PushedCommit.of_run/1`"
  attr :names, :map, required: true, doc: "the workspace's workflow names"
  attr :cancelling, :boolean, default: false

  def member_steps(assigns) do
    %{run: run, sessions: sessions} = assigns
    alive = alive?(run)
    items = Enum.group_by(member_items(assigns), &session_at(sessions, &1.place))

    names =
      sessions
      |> Enum.map(&(&1.workflow && Apiary.Stages.workflow_name(assigns.names, &1.workflow)))
      |> Apiary.Runs.Sessions.names()

    nodes =
      for {{session, name}, n} <- Enum.with_index(Enum.zip(sessions, names), 1) do
        entry(
          key: n,
          kind: :member_session,
          name: name || session_name(nil, n),
          state: session.state || member_state(run.state),
          at: session.started_at,
          ended_at: session.ended_at || member_ended_at(run),
          # No clock beside a running step: the run's counts.
          since: nil,
          open: true,
          items: Map.get(items, session, [])
        )
      end

    assigns =
      assign(assigns,
        alive: alive,
        nodes: nodes,
        heading: heading(nil, {run.state, false}, alive, assigns.cancelling)
      )

    ~H"""
    <section id="member-steps" class="q-prep" aria-labelledby="member-steps-h">
      <div class="q-prep-hd">
        <h2 id="member-steps-h">{@heading}</h2>
        <.duration
          :if={@run.duration_ms}
          id="member-steps-total"
          ms={@run.duration_ms}
          class="q-prep-total"
        />
        <.duration
          :if={@alive}
          id="member-steps-total"
          elapsed_seconds={0}
          elapsed_at={@run.started_at}
          so_far
          class="q-prep-total"
        />
      </div>
      <.time_legend first={gettext("Time")} second={gettext("Took")} />
      <ol class="q-prep-steps">
        <li :for={node <- @nodes}>
          <.flow id={"member-step-#{node.key}"} node={node} alive={@alive}>
            <ol :if={node.items != []} class="q-tl q-lanes-1">
              <RunPageComponents.timeline_item
                :for={item <- on_rail(node.items)}
                id={"member-#{item.id}"}
                item={item}
                started_at={@run.started_at}
                seq_path={nil}
              />
            </ol>
          </.flow>
        </li>
      </ol>
    </section>
    """
  end

  # What the run sent, in time order, as rows of the Timeline
  # (`ApiaryWeb.RunPageComponents.timeline_item/1`), each at its `time`. `place` is the
  # time that it is sorted by, which differs only for a commit (`pushed_commits/1`).
  defp member_items(%{run: run, outputs: outputs, commits: commits}) do
    pushed =
      for output <- outputs,
          do:
            Map.merge(output, %{kind: :pushed, id: "push-" <> output.public_id, time: output.at})

    committed =
      for {commit, n} <- commits |> Enum.flat_map(&pushed_commits/1) |> Enum.with_index(1),
          do: Map.merge(commit, %{kind: :committed, id: "commit-#{n}"})

    ended =
      if run.exited_at && run.state in ~w(completed failed cancelled),
        do: [%{kind: :member_end, id: "end", time: run.exited_at, state: run.state}],
        else: []

    lane = %{index: 0, id: "main", type: nil, rail: 0, color: :main, overflow: false}

    (pushed ++ committed ++ ended)
    |> Enum.map(&Map.put_new(&1, :place, &1.time))
    |> Enum.sort_by(& &1.place, DateTime)
    |> Enum.map(&Map.merge(&1, %{sequence: nil, lane: lane, link: nil, who: false}))
  end

  # The commits of one push, in git's order, in which the time does not always rise: none
  # has a place before the commit it follows, and none a place after the push. A push
  # reported without them is its newest commit alone, when Qory Apiary stored it.
  defp pushed_commits(%{commits: [_ | _] = commits, at: at}) do
    commits
    |> Enum.map_reduce(nil, fn entry, last ->
      {:ok, time, 0} = DateTime.from_iso8601(entry["time"])
      place = Enum.max([last || time, time], DateTime)

      {%{
         commit: entry["commit"],
         subject: entry["subject"],
         time: time,
         place: Enum.min([place, at], DateTime)
       }, place}
    end)
    |> elem(0)
  end

  defp pushed_commits(%{commit: commit, at: at}),
    do: [%{commit: commit, subject: nil, time: at}]

  # The session of `sessions` that ran at `time`: the last that had started, else the first.
  defp session_at([first | _rest] = sessions, time) do
    sessions
    |> Enum.reverse()
    |> Enum.find(first, &(DateTime.compare(&1.started_at, time) != :gt))
  end

  # `items`, each with its part of the line that joins them; one alone has none.
  defp on_rail([item]), do: [Map.put(item, :rails, [])]

  defp on_rail(items) do
    last = length(items) - 1

    for {item, n} <- Enum.with_index(items) do
      part = if(n == 0, do: :from, else: if(n == last, do: :to, else: :through))
      Map.put(item, :rails, [%{rail: 0, color: :main, part: part}])
    end
  end

  # The state of a session that no report ended: its run's.
  defp member_state("completed"), do: "succeeded"
  defp member_state(state) when state in ~w(running cancelled paused), do: state
  defp member_state(_state), do: "failed"

  # When a run that a member had ended: its exit, or, for one that the member left, with no
  # exit, its start and how long it took.
  defp member_ended_at(%{exited_at: %DateTime{} = at}), do: at

  defp member_ended_at(%{started_at: at, duration_ms: ms}) when is_integer(ms),
    do: DateTime.add(at, ms, :millisecond)

  defp member_ended_at(_run), do: nil

  attr :id, :string, required: true
  attr :node, :map, required: true
  attr :alive, :boolean, required: true
  attr :times, :boolean, default: true, doc: "whether the row shows its start and duration"
  slot :inner_block

  # One step's row. A step that did not run is a grey row with "Skipped" and no content.
  # Stop machine with no event to show is a row with no content too: its words
  # contain the report's state, so its mark has no text for a screen reader. Any other
  # step opens to its events and its steps.
  defp flow(%{node: %{state: "skipped"}} = assigns) do
    ~H"""
    <div id={@id} class="q-hd q-prep-row q-prep-skipped" data-state="skipped">
      <span class="size-3"></span>
      <.state_mark state="skipped" />
      <span class="q-k q-prep-name">{@node.name}</span>
      <span class="q-t">
        <span class="q-tc1 q-prep-cell"></span>
        <span class="q-tc2 q-prep-cell q-prep-skip">{gettext("Skipped")}</span>
      </span>
    </div>
    """
  end

  # A step of a queued run that has not run yet: a grey row with no mark, no time
  # and no content.
  defp flow(%{node: %{state: "not_run"}} = assigns) do
    ~H"""
    <div id={@id} class="q-hd q-prep-row q-prep-skipped" data-state="not_run">
      <span class="size-3"></span>
      <span class="q-prep-unrun self-center" aria-hidden="true"></span>
      <span class="q-k q-prep-name">{@node.name}</span>
      <span class="q-t">
        <span class="q-tc1 q-prep-cell"></span>
        <span class="q-tc2 q-prep-cell"></span>
      </span>
    </div>
    """
  end

  defp flow(%{node: %{clean_up: kind, events: []}} = assigns) when kind != nil do
    ~H"""
    <div id={@id} class="q-hd q-prep-row" data-state={@node.state} data-clean-up={@node.clean_up}>
      <span class="size-3"></span>
      <.flow_head node={@node} alive={@alive} times={@times} id={@id} />
    </div>
    """
  end

  defp flow(assigns) do
    ~H"""
    <details
      id={@id}
      class="q-tool q-prep-step"
      data-state={@node.state}
      data-clean-up={@node.clean_up}
      open={flow_open?(@node)}
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary class="q-hd q-prep-row">
        <.icon name="hero-chevron-right-micro" class="q-chev size-3" />
        <.flow_head node={@node} alive={@alive} times={@times} id={@id} />
      </summary>
      <div class={["q-xb", @node.state == "failed" && "q-xb-bad"]}>
        {render_slot(@inner_block)}
      </div>
    </details>
    """
  end

  # A row is open when it appears while it runs or once it failed, unless its `open` is set.
  defp flow_open?(%{open: open}) when is_boolean(open), do: open
  defp flow_open?(%{state: state}), do: open?(state)

  attr :id, :string, required: true
  attr :node, :map, required: true
  attr :alive, :boolean, required: true
  attr :times, :boolean, required: true

  # A step row's mark, name, words, start and duration; while it runs, a clock that ticks
  # from its start.
  defp flow_head(assigns) do
    assigns = assign(assigns, :ticking, assigns.alive and assigns.node.ticking)

    ~H"""
    <.clean_up_mark :if={@node.clean_up} kind={@node.clean_up} />
    <.state_mark :if={!@node.clean_up} state={@node.state} pulse={@ticking} />
    <span class="q-k q-prep-name">{@node.name}</span>
    <span :if={@node.text} class="q-s">{@node.text}</span>
    <span class="q-t">
      <span :if={@node.state == "running" and !@node.clean_up} class="q-running">
        {gettext("Running")}
      </span>
      <span class="q-tc1 q-prep-cell"><.clock :if={@times && @node.at} at={@node.at} /></span>
      <span class="q-tc2 q-prep-cell">
        <.duration :if={@times && @node.duration_ms} ms={@node.duration_ms} class="q-d" />
        <.duration
          :if={@times and @ticking and @node.since != nil}
          id={"#{@id}-clock"}
          elapsed_seconds={0}
          elapsed_at={@node.since}
          class="q-d"
        />
      </span>
    </span>
    """
  end

  attr :kind, :atom, required: true

  # Stop machine's mark, from the pool starter's last report (`clean_up/3`).
  defp clean_up_mark(assigns) do
    ~H"""
    <%= case @kind do %>
      <% :gone -> %>
        <.icon name="hero-check-circle-micro" class="q-prep-ok size-4 self-center" />
        <span class="sr-only">{gettext("Succeeded")}</span>
      <% :delete_failed -> %>
        <.icon name="hero-x-circle-micro" class="q-prep-bad size-4 self-center" />
        <span class="sr-only">{gettext("Failed")}</span>
      <% kind when kind in [:deleting, :waiting] -> %>
        <.icon name="hero-ellipsis-horizontal-circle-micro" class="q-running size-4 self-center" />
      <% _none -> %>
        <.icon name="hero-minus-circle-micro" class="text-faint size-4 self-center" />
    <% end %>
    """
  end

  attr :lines, :list, required: true, doc: "`{label, value}` each"

  # A step's events and facts: an event with its time, a fact with its words.
  defp events(assigns) do
    ~H"""
    <dl :if={@lines != []} class="q-prep-facts">
      <%= for {label, value} <- @lines do %>
        <dt :if={match?({:external, _text}, label)}><.external_text text={elem(label, 1)} /></dt>
        <dt :if={!match?({:external, _text}, label)}>{label}</dt>
        <dd>
          <%= case value do %>
            <% {:at, at} -> %>
              <.clock at={at} />
            <% {:external, text} -> %>
              <.external_text text={text} />
            <% {:mono, text} -> %>
              <span class="font-mono text-[12.5px]"><.external_text text={text} /></span>
            <% {:rich, text} -> %>
              <.rich text={text} />
            <% {:duration, ms} -> %>
              <.duration ms={ms} />
            <% text -> %>
              {text}
          <% end %>
        </dd>
      <% end %>
    </dl>
    """
  end

  # The heading: the run, the pool it ran on, and its state, `{state, qory_paused}`. A run
  # no pool claimed has "Run" alone, with its state. A cancelling run has "Cancelling" for
  # its state.
  defp heading(machine, state, alive, cancelling) do
    run =
      if machine,
        do: gettext("Run on %{pool}", pool: ExternalText.line(machine.pool.name)),
        else: gettext("Run")

    case if(cancelling, do: gettext("Cancelling"), else: heading_state(state, alive)) do
      nil -> run
      word -> [run, " · ", word]
    end
  end

  # The run's state in the word of its badge (`ApiaryWeb.RunComponents.state_label/2`),
  # so the two agree, Stopped for a run that stopped on a fault in Qory; with no state
  # given, Running while the run is alive.
  defp heading_state({nil, _qory_paused}, true), do: gettext("Running")
  defp heading_state({nil, _qory_paused}, _alive), do: nil

  defp heading_state({state, qory_paused}, _alive),
    do: ApiaryWeb.RunComponents.state_label(state, qory_paused)

  ## The steps

  # The list's steps: Queue run, Request machine, Start machine, Prepare machine, Start
  # run, one Start session per agent session, Stop the run and Stop machine. A step that
  # did not run has a row only after a failed step (`after_failure/1`). `run` has the
  # times of Start run and Stop the run, and the sessions' workflows.
  defp nodes(preparation, removed, alive, session_open, wall, run) do
    machine = preparation.machine
    plan = plan(preparation, not alive and run.exited_at != nil)
    going_on = alive and is_nil(preparation.stopped)

    middle =
      if preparation[:prebuild],
        do: prebuild_nodes(preparation, plan, {alive, going_on, session_open}),
        else:
          [host_node("update", gettext("Bring the work item up to date"), plan.before)] ++
            Enum.zip_with(
              plan.sessions,
              session_names(plan.sessions, run.workflows),
              &session_node(&1, &2, alive, going_on, session_open, wall)
            ) ++
            [host_node("run-end", gettext("Before the run ends"), plan.ending)]

    # Prepare machine runs, on a live run, until a step of an agent session begins. A
    # prebuild from before has ended, so its list is never live.
    machine_going_on = going_on and Enum.all?(plan.sessions, &unbegun?/1)

    ([
       queue_node(machine),
       request_node(machine),
       start_node(preparation),
       prepare_machine_node(plan.machine, alive, machine_going_on),
       run_start_node(run.started_at, alive, run.refused)
     ] ++
       middle ++ [run_stop_node(run.exited_at, alive), remove_node(removed, machine, alive)])
    |> after_failure()
    |> elem(0)
  end

  # Start run and Stop the run: one moment each, the run's start and its end, so neither
  # has a duration. Each is open when it appears and holds the run's events of that
  # moment (the `events` slot). Start run is a missing step until the run starts, and
  # failed when Qory Apiary refused the run. Stop the run has no row while the run is
  # alive and has not ended; a run that ended with no Run ended, as one marked lost or
  # ended by the starter's report, has it Skipped.
  defp run_start_node(nil, alive, false), do: missing("run-start", gettext("Start run"), alive)

  defp run_start_node(at, _alive, refused) do
    node = run_node("run-start", :run_start, gettext("Start run"), at)
    if refused, do: %{node | state: "failed"}, else: node
  end

  defp run_stop_node(nil, true), do: nil

  defp run_stop_node(nil, false),
    do: entry(key: "run-stop", kind: :run_stop, name: gettext("Stop the run"), state: "skipped")

  defp run_stop_node(at, _alive),
    do: run_node("run-stop", :run_stop, gettext("Stop the run"), at)

  defp run_node(key, kind, name, at),
    do:
      entry(
        key: key,
        kind: kind,
        name: name,
        state: "succeeded",
        at: at,
        ended_at: at,
        duration_ms: nil,
        open: true
      )

  # A prebuild from before (the preparation's `prebuild`): `qory` built its image in one
  # session, so the session is the step Build the image, and its `dev.qory.run.built`
  # the step Save the outputs, with no Start session. One Build the image per place, as
  # a run has one session.
  defp prebuild_nodes(preparation, plan, {alive, going_on, session_open}) do
    places = plan.sessions

    builds =
      for place <- places,
          do: build_node(place, length(places), alive, going_on, session_open)

    builds ++ [built_node(preparation[:built], alive)]
  end

  # Build the image: the session's join, its wall and any other step of the session, then
  # Started and Finished as Run the agent has them, and the session's events. Failed
  # when one of its steps failed or the session failed, with the session's cause line
  # (`Apiary.Runs.Preparation.build_what/1`) when none of its steps failed, as a failed
  # step has a cause line.
  defp build_node(place, count, alive, going_on, session_open) do
    key = if place.index == 1 or count == 1, do: "build", else: "build-#{place.index}"
    sequence = place.session && place.session.sequence
    open = if alive or (sequence != nil and sequence == session_open), do: true

    steps =
      [place.join, place.wall | place.extra]
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(&{sequence(&1) || 0, &1.number})
      |> Enum.map(&step_node/1)

    session = agent_node(key, place, alive, open)
    fields = [key: key, kind: :build, name: gettext("Build the image")]
    node = group(fields, steps ++ [session], going_on and is_nil(place.session) and steps != [])
    ran? = session != nil and session.state != "skipped"
    step_failed? = Enum.any?(steps, &(&1.state == "failed"))

    %{
      node
      | children: steps,
        events: if(ran?, do: session.events, else: []),
        session: session && session.session,
        open: open,
        cause:
          if(ran? and session.state == "failed" and not step_failed?,
            do: Preparation.build_what(place.end || %{})
          )
    }
  end

  # Save the outputs of a prebuild from before (`Apiary.Runs.Preparation`'s `built`): its
  # `dev.qory.run.built`, with the image it reports. One event, so the row has its time
  # and no duration. Failed, with its cause line, when the image was not saved: the
  # report failed its check, or the run failed after the build and sent none.
  defp built_node(nil, alive), do: missing("outputs", gettext("Save the outputs"), alive)

  defp built_node(%{at: at, image: image, refused: refused} = built, _alive) do
    image = if(image, do: [{gettext("Image"), {:mono, image}}], else: [])

    entry(
      key: "outputs",
      kind: :outputs,
      name: gettext("Save the outputs"),
      state: if(refused, do: "failed", else: "succeeded"),
      at: at,
      ended_at: at,
      duration_ms: nil,
      events: if(refused, do: image, else: [{gettext("Outputs saved"), {:at, at}}] ++ image),
      cause: refused && built_cause(built)
    )
  end

  @doc """
  The cause line of an image that was not saved (`Apiary.Runs.Preparation`'s `built`),
  as a prebuild from before shows it under Save the outputs, as rich text: what
  happened, with the values that differ as code, then what the reader does about it,
  where there is a step to take (`t:Apiary.Runs.Preparation.built_fix/0`). Nil for an
  image that was saved.
  """
  @spec built_cause(Preparation.built() | nil) :: term
  def built_cause(%{refused: refused, fix: fix}) when refused != nil do
    case built_fix(fix) do
      nil -> built_what(refused)
      fix -> [built_what(refused), " ", fix]
    end
  end

  def built_cause(_built), do: nil

  @doc """
  How a run whose image was not saved ended, as the run page's header shows it: what
  happened, the first sentence of its cause line (`built_cause/1`), in plain text, with
  no advice: a run whose report failed its check, a prebuild from before or any other
  run. Nil for any other preparation, and for a prebuild from before lost or cancelled
  before its image arrived (`unsaved_line/1`).
  """
  @spec built_line(Preparation.t() | nil) :: String.t() | nil
  def built_line(%{built: %{refused: refused}}) when refused not in [nil, :lost, :cancelled],
    do: ApiaryWeb.RichText.plain_text(built_what(refused))

  def built_line(_preparation), do: nil

  @doc """
  How a prebuild from before ended that was lost or cancelled after its build finished
  and before an image arrived, as `built_line/1` has it; nil for any other
  preparation. The run page's header shows it only when the header has no other line on
  how the run ended: a lost or cancelled run often has one, the starter's outcome or the
  reason it was lost.
  """
  @spec unsaved_line(Preparation.t() | nil) :: String.t() | nil
  def unsaved_line(%{built: %{refused: refused}}) when refused in [:lost, :cancelled],
    do: built_what(refused)

  def unsaved_line(_preparation), do: nil

  defp built_what(:not_sent),
    do: gettext("The image was not saved: the build finished, but no image arrived.")

  defp built_what(:lost),
    do:
      gettext(
        "The image was not saved: the build finished, but the run was lost before an image arrived."
      )

  defp built_what(:cancelled),
    do:
      gettext(
        "The image was not saved: the build finished, but the run was cancelled before an image arrived."
      )

  defp built_what({:image_place, reported, expected}),
    do:
      rich_gettext(
        "The image was not saved: the run reported it at %{reported}, but this run saves images only under %{expected}.",
        reported: {:code, reported},
        expected: {:code, expected}
      )

  defp built_what({:environment_image, reported, {:destination, expected}}),
    do:
      rich_gettext(
        "The image was not saved: the run reported its environment image at %{reported}, but this run saves environment images only under %{expected}.",
        reported: {:code, reported},
        expected: {:code, expected}
      )

  defp built_what({:environment_image, reported, {:image, expected}}),
    do:
      rich_gettext(
        "The image was not saved: the run reported that it started from %{reported}, but this run starts from %{expected}.",
        reported: {:code, reported},
        expected: {:code, expected}
      )

  defp built_what({:form, member}),
    do:
      rich_gettext("The image was not saved: %{member} in the image report %{rule}.",
        member: {:code, member},
        rule: form_rule(member)
      )

  defp built_what(:no_destination),
    do:
      gettext(
        "The image was not saved: this run has no registry address to check the image against."
      )

  defp built_what(:not_build),
    do:
      gettext(
        "The environment image was not saved, because this run was not asked to build it. Later runs are not affected."
      )

  # The rule of the image report's member that the report broke
  # (`Apiary.Dispatches.Built`).
  defp form_rule(member) when member in ["image", "environment_image"],
    do:
      rich_gettext(
        "is not a registry address pinned by its digest, %{digest} and 64 lower-case hexadecimal digits, of at most 327 characters",
        digest: {:code, "@sha256:"}
      )

  defp form_rule("size"),
    do: gettext("is not a whole number of bytes from 1 to 9,007,199,254,740,991")

  defp form_rule("commit"), do: gettext("is not 40 or 64 lower-case hexadecimal characters")
  defp form_rule("environment_ref"), do: gettext("is not 1 to 200 characters")

  defp built_fix(:machine_log),
    do:
      rich_gettext("Read the machine log under %{step} for the cause.",
        step: {:b, gettext("Start machine")}
      )

  defp built_fix({:pool_log, pool}),
    do: rich_gettext("Read the cause in the log of %{pool} on its host.", pool: {:b, pool})

  defp built_fix({:support, run}), do: gettext("Contact support with run %{run}.", run: run)

  defp built_fix(nil), do: nil

  defp unbegun?(place),
    do: is_nil(place.session) and is_nil(place.join) and is_nil(place.wall) and place.extra == []

  # Where each step of the run goes: `machine`, the steps of Prepare machine, and
  # `sessions`, one place per agent session in the order they started, each with its
  # join, its wall, the other steps between its start and the next session's, its pushes
  # and the versions it saved. A join belongs to the first agent session that starts
  # after it, else to a session that has not started, after the others. A wall goes to
  # the session of the last join before it when no agent session started between the
  # two, else to the last session that started before it. Any other step that runs after
  # the first session's start goes to the last session that started before it, by its
  # start, else by its exit: an after to its pushes, any other to its steps. A push goes
  # to the last session that started before it; a version to the last that started
  # before its time. A step or a push with no session, as on a run that failed before any
  # session started, goes to a session that has not started. The `image` step of a
  # prebuild from before, which Forager wrote in the session's join after the session's
  # start, goes to Prepare machine. Helper steps, and the step of the kind `machine` of a
  # run a pool claimed, which is Start machine, have no place.
  #
  # A run with a `commit` or a `merge` step has the host's steps around its agent
  # sessions apart (`put_host_steps/3`): `before`, those before the first agent session
  # starts, and each session's `after`, those after it, in place of its pushes. Its `after`
  # steps, and its `host` steps after a session's start, are among them
  # (`with_host_steps/1`). Once the run has ended with its exit (`ended`), the last
  # session's go to `ending`, unless a session that has not started has a step; a run
  # marked lost keeps them in the session. Any other run has both empty.
  defp plan(preparation, ended \\ false) do
    preparation = with_host_steps(preparation)

    steps =
      preparation.steps
      |> Enum.reject(&helper?/1)
      |> Enum.reject(&(preparation.machine != nil and &1.kind == "machine"))

    places =
      for {session, index} <- Enum.with_index(sessions(preparation), 1) do
        place(index, session, session.end)
      end

    # The session that has not started; for a run with no session's start at all, it has
    # how the run's session ended (`Apiary.Runs.Preparation`).
    next =
      place(length(places) + 1, nil, if(places == [], do: Map.get(preparation, :session_end)))

    {machine, places, next} =
      Enum.reduce(steps, {[], places, next}, fn step, {machine, places, next} ->
        case place_of(step, places, steps, preparation[:prebuild]) do
          :machine ->
            {[step | machine], places, next}

          :next ->
            {machine, places, put_step(next, step)}

          {:outputs, i} ->
            {machine, update_place(places, i, &%{&1 | pushes: &1.pushes ++ [step]}), next}

          index ->
            {machine, update_place(places, index, &put_step(&1, step)), next}
        end
      end)

    {before, places, next} =
      if host_steps?(preparation),
        do: put_host_steps(pushes(preparation), places, next),
        else: put_pushes(pushes(preparation), places, next)

    {places, next} =
      Enum.reduce(Map.get(preparation, :outputs, []), {places, next}, fn version, acc ->
        {places, next} = acc

        case started_by(places, version.at) do
          nil ->
            {places, %{next | versions: next.versions ++ [version]}}

          %{index: i} ->
            {update_place(places, i, &%{&1 | versions: &1.versions ++ [version]}), next}
        end
      end)

    used? =
      places == [] or next.join != nil or next.wall != nil or next.extra != [] or
        next.pushes != [] or next.versions != []

    {places, ending} =
      if ended and not used?,
        do: {update_place(places, length(places), &%{&1 | after: []}), List.last(places).after},
        else: {places, []}

    %{
      machine: Enum.reverse(machine),
      before: before,
      sessions: if(used?, do: places ++ [next], else: places),
      ending: ending
    }
  end

  # Whether the run has a `commit` or a `merge` step: then the host's steps around its
  # agent sessions are apart from Save the outputs (`plan/2`).
  defp host_steps?(preparation), do: Enum.any?(pushes(preparation), &(&1.kind in @host_kinds))

  # The preparation with the steps that qory runs between a commit or a merge and the push
  # moved from `steps` to `after_session`: the tests, `after`, and the hooks at a session's
  # end, `host`. A `host` step before the first session, a hook at its start, prepares it
  # and stays. A run with no `commit` or `merge` step is as it was.
  defp with_host_steps(preparation) do
    if host_steps?(preparation) do
      places = for session <- sessions(preparation), do: %{session: session}

      {moved, steps} =
        Enum.split_with(preparation.steps, fn step ->
          step.kind == "after" or
            (step.kind == "host" and session_before(places, step) != nil)
        end)

      %{preparation | steps: steps, after_session: preparation.after_session ++ moved}
    else
      preparation
    end
  end

  # A push goes to the last session that started before it, else to the session that has
  # not started. No step goes to `before`.
  defp put_pushes(pushes, places, next) do
    {places, next} =
      Enum.reduce(pushes, {places, next}, fn push, {places, next} ->
        case started_before(places, sequence(push)) do
          nil -> {places, %{next | pushes: next.pushes ++ [push]}}
          %{index: i} -> {update_place(places, i, &%{&1 | pushes: &1.pushes ++ [push]}), next}
        end
      end)

    {[], places, next}
  end

  # A host step goes to the `after` of the last agent session that started before it, else
  # to `before`, as qory's merge before the first session.
  defp put_host_steps(steps, places, next) do
    Enum.reduce(steps, {[], places, next}, fn step, {before, places, next} ->
      case session_before(places, step) do
        nil ->
          {before ++ [step], places, next}

        %{index: i} ->
          {before, update_place(places, i, &%{&1 | after: &1.after ++ [step]}), next}
      end
    end)
  end

  # The last place whose session started before `step`: by sequence, else, for a session
  # read with none, by time. Nil for none.
  defp session_before(places, step) do
    seq = sequence(step)
    at = step.started_at || step.exited_at

    places
    |> Enum.filter(fn %{session: session} ->
      cond do
        is_integer(session.sequence) and is_integer(seq) ->
          session.sequence < seq

        is_nil(session.sequence) and match?(%DateTime{}, at) ->
          DateTime.compare(session.started_at, at) != :gt

        true ->
          false
      end
    end)
    |> List.last()
  end

  defp place(index, session, finished),
    do: %{
      index: index,
      session: session,
      end: finished,
      join: nil,
      wall: nil,
      extra: [],
      pushes: [],
      versions: [],
      after: []
    }

  # The place's `wall` is the start of the session's wall alone. The steps of the kind
  # `wall` that start or remove another container are extra steps.
  defp put_step(place, %{kind: "join"} = step) when is_nil(place.join), do: %{place | join: step}

  defp put_step(place, %{kind: "wall", sent_name: "start the wall"} = step)
       when is_nil(place.wall),
       do: %{place | wall: step}

  defp put_step(place, step), do: %{place | extra: place.extra ++ [step]}

  defp update_place(places, index, fun),
    do: Enum.map(places, &if(&1.index == index, do: fun.(&1), else: &1))

  # A step's place among the events: the sequence of its start, else of its exit.
  defp sequence(step), do: step.started_sequence || step.exited_sequence

  defp place_of(%{kind: "image"}, _places, _steps, true), do: :machine
  defp place_of(step, places, steps, _prebuild), do: place_of(step, places, steps)

  defp place_of(step, places, steps) do
    seq = sequence(step)
    first = List.first(places)

    cond do
      step.kind == "join" ->
        next_place(places, seq)

      step.kind == "wall" ->
        case wall_join(steps, places, seq) do
          %{} = join -> place_of(join, places, steps)
          nil when first == nil -> :next
          nil -> started_before(places, seq).index
        end

      first == nil or seq == nil or first.session.sequence == nil or
          seq < first.session.sequence ->
        :machine

      # Forager writes a session's start as its join ends, so every later step of the
      # session comes after its start. A step with only its exit is placed by its exit.
      step.kind in @output_kinds ->
        {:outputs, started_before(places, seq).index}

      true ->
        started_before(places, seq).index
    end
  end

  # The place of the first agent session that started after `seq`, else the session that
  # has not started.
  defp next_place(places, seq) do
    case started_after(places, seq) do
      nil -> :next
      %{index: i} -> i
    end
  end

  # The join a wall at `seq` starts the wall of: the last join before it, when no agent
  # session started between the two. Nil for none, as for a wall whose sequence is not
  # known.
  defp wall_join(_steps, _places, nil), do: nil

  defp wall_join(steps, places, seq) do
    join =
      steps
      |> Enum.filter(&(&1.kind == "join" and is_integer(sequence(&1)) and sequence(&1) < seq))
      |> Enum.max_by(&sequence/1, fn -> nil end)

    if join != nil and
         not Enum.any?(
           places,
           &(is_integer(&1.session.sequence) and
               &1.session.sequence > sequence(join) and
               &1.session.sequence < seq)
         ),
       do: join
  end

  # The first place whose session started after `seq`; nil for none.
  defp started_after(_places, nil), do: nil

  defp started_after(places, seq),
    do: Enum.find(places, &(is_integer(&1.session.sequence) and &1.session.sequence > seq))

  # The last place whose session started before `seq`, else the first; nil for no place.
  defp started_before(places, nil), do: List.first(places)

  defp started_before(places, seq) do
    places
    |> Enum.filter(&(is_integer(&1.session.sequence) and &1.session.sequence < seq))
    |> List.last() || List.first(places)
  end

  # The last place whose session started no later than `at`, else the first; nil for no
  # place.
  defp started_by(places, at) do
    places
    |> Enum.filter(&(DateTime.compare(&1.session.started_at, at) != :gt))
    |> List.last() || List.first(places)
  end

  # The steps in order, each step that did not run kept, as skipped, only when a failed
  # step comes before it and no step ran between the two; any other is left out, as a
  # session's Save the outputs when the session saved nothing. A step that ran and did not
  # fail clears the failure for the steps after it, as a later session that ran does. A
  # step made of steps counts as failed after its steps. Returns the steps and whether
  # the last step that ran failed.
  defp after_failure(nodes, failed \\ false) do
    {kept, failed} =
      Enum.map_reduce(nodes, failed, fn
        nil, failed ->
          {nil, failed}

        # Start run and Stop the run are moments of the run, not steps that ran after the
        # failed one: they keep the failure for the steps after them. A refused run's
        # Start run failed; Stop the run of a run that ended with no Run ended is Skipped
        # after no failure too.
        %{kind: kind} = node, failed when kind in [:run_start, :run_stop] ->
          {node, failed or node.state == "failed"}

        %{state: "skipped"} = node, failed ->
          {if(failed, do: node), failed}

        %{children: []} = node, _failed ->
          {node, node.state == "failed"}

        node, failed ->
          {children, failed_inside} = after_failure(node.children, failed)
          {%{node | children: children}, failed_inside or node.state == "failed"}
      end)

    {Enum.reject(kept, &is_nil/1), failed}
  end

  # A step of the list. `at` is its start, `since` when its clock starts while it runs,
  # `ended_at` its end. `ticking` is whether its clock counts while it runs. `open` is
  # whether it is open when it appears, nil for open while it runs or once it failed.
  # `step` is the run's step it shows, `session` the agent session of Run the agent, and
  # `clean_up` the starter's report that Stop machine shows.
  defp entry(fields) do
    fields = Map.new(fields)
    state = fields.state

    defaults = %{
      at: nil,
      ended_at: nil,
      events: [],
      versions: [],
      children: [],
      text: nil,
      open: nil,
      ticking: state == "running",
      step: nil,
      session: nil,
      clean_up: nil,
      cause: nil
    }

    node = Map.merge(defaults, fields)

    node
    |> Map.put_new(:since, node.at)
    |> Map.put_new_lazy(:duration_ms, fn ->
      if state != "running", do: ms_between(node.at, node.ended_at)
    end)
  end

  # A step that did not run: skipped once the run has ended, no row while it is alive.
  defp missing(_key, _name, true), do: nil

  defp missing(key, name, false),
    do: entry(key: key, kind: :skipped, name: name, state: "skipped")

  # A step made of steps: failed when one failed; else running when one runs or
  # `going_on`, so it shows no end between two of its steps; else cancelled when one was
  # cancelled; else paused when an agent session paused; else succeeded. Skipped when
  # none ran. It spans from the first one's start
  # to the last one's end, and its clock counts while one of its steps counts.
  defp group(fields, children, going_on) do
    ran = Enum.reject(children, &(is_nil(&1) or &1.state == "skipped"))
    states = Enum.map(ran, & &1.state)

    state =
      cond do
        ran == [] -> "skipped"
        "failed" in states -> "failed"
        "running" in states or going_on -> "running"
        "cancelled" in states -> "cancelled"
        "paused" in states -> "paused"
        true -> "succeeded"
      end

    ends = ran |> Enum.map(& &1.ended_at) |> Enum.reject(&is_nil/1)

    entry(
      Keyword.merge(fields,
        state: state,
        at: ran |> Enum.map(& &1.at) |> earliest(),
        ended_at: if(ends != [], do: Enum.max(ends, DateTime)),
        children: Enum.reject(children, &is_nil/1),
        ticking: Enum.any?(ran, & &1.ticking)
      )
    )
  end

  # A step of the run. The row of one of `@new_row_kinds` is a new row once it failed, so
  # it opens on an open page (`flow/1` keeps the `open` a row mounted with).
  defp step_node(step) do
    key =
      if step.kind in @new_row_kinds and step.state == "failed",
        do: "step-#{step.number}-failed",
        else: "step-#{step.number}"

    entry(
      key: key,
      kind: :step,
      name: Preparation.row_name(step),
      state: step.state,
      at: step.started_at || step.exited_at,
      ended_at: step.exited_at,
      duration_ms: step.duration_ms,
      step: step
    )
  end

  defp queue_node(%{queued_at: %DateTime{} = at} = machine) do
    entry(
      key: "queue",
      kind: :queue,
      name: gettext("Queue run"),
      state: "succeeded",
      at: at,
      ended_at: machine.requested_at,
      events: [{gettext("Queued"), {:at, at}}]
    )
  end

  defp queue_node(_machine), do: nil

  # A queued run's list: Queue run, running since the run of the queue began
  # to wait, then each step after it, not run yet.
  defp queued_nodes(%{queued_at: at} = queued, workflows) do
    reason =
      queued
      |> Map.get(:reason)
      |> with_key_page(Map.get(queued, :organisation))
      |> with_run_page(Map.get(queued, :organisation), Map.get(queued, :workspace))
      |> with_variables_page(Map.get(queued, :organisation), Map.get(queued, :workspace))

    type = Map.get(queued, :machine_type)

    queue =
      entry(
        key: "queue",
        kind: :queue,
        name: gettext("Queue run"),
        state: "running",
        at: at,
        events:
          [{gettext("Queued"), {:at, at}}] ++
            if(type,
              do: [{gettext("Machine type"), {:rich, MachineTypeWords.fact_words(type)}}],
              else: []
            ),
        why: waiting_words(reason, type),
        fix: waiting_fix(reason, queued)
      )

    later =
      for {key, name} <- [
            {"request", gettext("Request machine")},
            {"start", gettext("Start machine")},
            {"prepare", gettext("Prepare machine")},
            {"run-start", gettext("Start run")},
            {"session", session_name(Map.get(workflows, :next), 1)},
            {"run-stop", gettext("Stop the run")},
            {"remove", gettext("Stop machine")}
          ],
          do: entry(key: key, kind: :not_run, name: name, state: "not_run")

    [queue | later]
  end

  @doc """
  When a queued run starts, as rich text, for a wait on its model keys
  (Apiary.Runs.Waiting): "Starts at 14:00" for a wait on a limit, else "Starts when Team
  sign-ins is valid." or "Starts after Night runs has a new value.", the key's
  name a link to its page in `organisation`, nil for none; for a wait on variables, the
  line that asks for them, "Add SITE_URL to example/site's variables.", the
  target's name a link to its Secrets and variables tab in `organisation` and `workspace`.
  Nil for any other reason.
  """
  # For a run whose work item a member has, "With sam", or "With you" for that member
  # (`with_member/1`).
  @spec starts_words(term, map | nil, map | nil) :: term
  def starts_words(reason, organisation, workspace \\ nil)

  def starts_words({kind, _provider, _key} = reason, organisation, _workspace)
      when kind in [:cooldown, :cooldown_or_new_key, :sign_in, :refreshing, :restart, :new_key],
      do: reason |> with_key_page(organisation) |> waiting_words()

  def starts_words({kind, _value} = reason, _organisation, _workspace)
      when kind in [:report_wait, :member],
      do: waiting_words(reason)

  def starts_words({:variables, _target, _names} = reason, organisation, workspace),
    do: reason |> with_variables_page(organisation, workspace) |> waiting_words()

  def starts_words(_reason, _organisation, _workspace), do: nil

  defp starts_at(until), do: gettext("Starts at %{time}", time: cooldown_time(until))

  @doc """
  Why a queued run waits (Apiary.Runs.Waiting), as rich text: its first words are the
  reason. `type` is the run's machine type, `%{key: key, name: name, spec: spec}`, nil
  for none.
  """
  @spec waiting_words(term, map | nil) :: term
  def waiting_words({:no_fit, key, _pool}, %{spec: %{} = spec} = type) do
    name = type[:name] || key

    rich_gettext("Waiting for a machine: no pool offers a machine that fits %{type}.",
      type: MachineTypeWords.fitted(name, key, spec)
    )
  end

  def waiting_words({:no_fit, key, _pool}, _type),
    do: gettext("Waiting: no pool can start machine type %{name}", name: key)

  def waiting_words(reason, _type), do: waiting_words(reason)

  # Who fixes why a queued run waits; nil where nobody does. An instance admin reads that
  # an instance admin fixes the type, or the pool's admin adds an offer: "Qory Pool" for
  # the instance's pool. Anyone else reads "Contact support with run …" in place of the
  # instance admin: an organisation's people never see the word "instance", and "support"
  # is how they reach the instance admins. For a pool that is not the instance's, they also read that they
  # can ask the pool's admin for an offer.
  defp waiting_fix({:no_fit, _key, pool}, %{instance_admin: true}) when not is_nil(pool),
    do:
      gettext(
        "An instance admin makes the type fit an offer in Instance settings › Machine types, or the admin of %{pool} adds an offer that fits.",
        pool: pool_words(pool)
      )

  defp waiting_fix({:no_fit, _key, :instance}, %{run: run}),
    do: gettext("Contact support with run %{run}.", run: run)

  defp waiting_fix({:no_fit, _key, pool}, %{run: run}) when is_binary(pool),
    do:
      gettext(
        "Contact support with run %{run}, or ask the admin of %{pool} to add an offer that fits.",
        run: run,
        pool: pool_words(pool)
      )

  defp waiting_fix(_reason, _queued), do: nil

  # A reason about a model key (`Apiary.Runs.Waiting`: `{kind, provider's public id, key}`)
  # with the path of the key's page, Organisation settings › Model provider keys, in place of
  # the provider's id; none without the run's organisation.
  defp with_key_page({kind, _provider_id, %{id: nil, identity: identity}}, _organisation)
       when kind in [:refreshing, :restart, :sign_in, :new_key],
       do: {kind, identity, nil}

  defp with_key_page({kind, provider_id, %{id: id, identity: identity}}, %{} = organisation)
       when kind in [:refreshing, :restart, :sign_in, :new_key] and is_binary(provider_id) do
    {kind, identity, ~p"/#{organisation}/settings/model-providers/#{provider_id}/keys/#{id}/edit"}
  end

  defp with_key_page({kind, _provider_id, %{identity: identity}}, nil)
       when kind in [:refreshing, :restart, :sign_in, :new_key],
       do: {kind, identity, nil}

  defp with_key_page(reason, _organisation), do: reason

  # The run that builds the environment image a run waits for, by its number, with the
  # path of its page where the organisation and the workspace are known, else nil. A
  # run that builds before its claim registered it has no number yet.
  defp with_run_page({:image, target, {:running, %{number: n}}}, organisation, workspace)
       when is_integer(n) do
    path =
      if is_map(organisation) and is_map(workspace),
        do: ~p"/#{organisation}/#{workspace}/runs/#{n}"

    {:image, target, {:running, n, path}}
  end

  defp with_run_page({:place_run, %{number: n}}, organisation, workspace)
       when is_integer(n) do
    path =
      if is_map(organisation) and is_map(workspace),
        do: ~p"/#{organisation}/#{workspace}/runs/#{n}"

    {:place_run, n, path}
  end

  defp with_run_page(reason, _organisation, _workspace), do: reason

  # A wait on variables with the path of its target's Secrets and variables tab where the
  # organisation and the workspace are known, else nil.
  defp with_variables_page({:variables, target, names}, organisation, workspace) do
    path =
      if is_map(organisation) and is_map(workspace),
        do: VariablesWords.path(organisation, workspace, target)

    {:variables, target, names, path}
  end

  defp with_variables_page(reason, _organisation, _workspace), do: reason

  defp pool_words(:instance), do: gettext("Qory Pool")
  defp pool_words(pool), do: ExternalText.line(pool)

  # with_member/1 is who has a run or the work item it waits for: "With dana", or "With you"
  # where that is the reader.
  @doc false
  @spec with_member(Apiary.Runs.Waiting.member()) :: String.t()
  def with_member(%{you: true}), do: gettext("With you")
  def with_member(%{name: name}), do: gettext("With %{member}", member: name)

  # Why a queued run waits (`Apiary.Runs.Waiting`), in one sentence whose first words are
  # the reason. A pool's name came from a person and is shown as a text an external
  # system sent. The instance's pool has no numbers: its count covers the runs of other
  # organisations.
  defp waiting_words({:member, member}), do: with_member(member)

  defp waiting_words(:harness), do: gettext("Waiting until Qory Apiary reads the harness.")

  defp waiting_words(:no_pool), do: gettext("Waiting: no pool can take the run")

  # A wait on a limit reads when the run starts; a wait that ends when a key is signed in
  # again, or has a new value, names the key (`starts_words/2`).
  defp waiting_words({kind, _provider, until})
       when kind in [:cooldown, :cooldown_or_new_key],
       do: starts_at(until)

  defp waiting_words({:report_wait, until}), do: starts_at(until)

  # A wait on variables reads as the run it continues stopped: which names to add, the
  # target's name a link to its Secrets and variables tab where there is a path.
  defp waiting_words({:variables, target, names, path}),
    do: VariablesWords.line(names, target, path)

  # The key's name, its label or else its identity line, is a link to the key's edit page.
  # A refresh, and one after the server starts again, end with the key signed in again,
  # as a person's new sign-in does.
  defp waiting_words({kind, key, path}) when kind in [:sign_in, :refreshing, :restart],
    do: rich_gettext("Starts when %{name} is valid.", name: key_link(path, key))

  defp waiting_words({:new_key, key, path}),
    do: rich_gettext("Starts after %{name} has a new value.", name: key_link(path, key))

  # The run that holds the place, of this work item or another, by its number, "#14", a
  # link to its page, which names its work item, where there is a path; a run its claim
  # has not registered yet has no number.
  defp waiting_words({:place_run, number, path}),
    do: rich_gettext("Waiting for run %{run} to end.", run: run_link(path, number))

  defp waiting_words({:place_run, _run}), do: gettext("Waiting for another run to end.")

  # A collection's title came from an external system.
  defp waiting_words({:base, title}),
    do:
      rich_gettext("Waiting for checks to pass on the base of %{collection}.",
        collection: {:code, ExternalText.line(title)}
      )

  # The run's number, "#128", is a link to its page where there is a path.
  defp waiting_words({:image, _target, {:running, number, path}}),
    do:
      rich_gettext("Waiting for the environment image: run %{run} is building it.",
        run: run_link(path, number)
      )

  defp waiting_words({:image, target, {:running, _run}}),
    do: gettext("Waiting for the environment image of %{target}.", target: target)

  defp waiting_words({:image, target, nil}),
    do: gettext("Waiting for the environment image of %{target}.", target: target)

  defp waiting_words({:busy, :instance}),
    do: gettext("Waiting for a machine: Qory Pool runs all of its machines.")

  defp waiting_words({:busy, pool, in_use, limit}),
    do:
      ngettext(
        "Waiting for a machine: %{pool} runs %{in_use} of its %{number} machine.",
        "Waiting for a machine: %{pool} runs %{in_use} of its %{number} machines.",
        limit,
        pool: ExternalText.line(pool),
        in_use: Format.number(in_use),
        number: Format.number(limit)
      )

  defp waiting_words({:behind, n}),
    do:
      ngettext(
        "Waiting for a machine: %{number} run was queued before this one.",
        "Waiting for a machine: %{number} runs were queued before this one.",
        n,
        number: Format.number(n)
      )

  defp waiting_words({:pool, name}) when is_binary(name),
    do: gettext("Waiting for %{node} to run it.", node: ExternalText.line(name))

  defp waiting_words(_reason), do: nil

  defp run_link(nil, number), do: Apiary.Runs.Run.number_ref(number)
  defp run_link(path, number), do: {:link, path, Apiary.Runs.Run.number_ref(number)}

  defp key_link(nil, identity), do: ExternalText.line(identity)
  defp key_link(path, identity), do: {:link, path, ExternalText.line(identity)}

  @doc false
  # cooldown_time/2 is the end of a cooldown in the reader's time zone at `now`, as a key's
  # row on Model provider keys shows it (`ApiaryWeb.Format.week_time/2`): the time of day
  # alone on the reader's day, "14:00", the weekday on one of the six days after it,
  # "Fri 14:00", else with its date, "26 Sept, 14:00".
  @spec cooldown_time(DateTime.t(), DateTime.t()) :: String.t()
  def cooldown_time(until, now \\ DateTime.utc_now()), do: Format.week_time(until, now)

  defp request_node(nil), do: nil

  defp request_node(machine) do
    type =
      if machine.machine_type,
        do: {:rich, MachineTypeWords.requested(machine.machine_type, machine.machine_type.spec)},
        else: gettext("pool default")

    entry(
      key: "request",
      kind: :request,
      name: gettext("Request machine"),
      state: "succeeded",
      at: machine.requested_at,
      ended_at: machine.started.started_at,
      duration_ms: machine.requested_ms,
      events: [
        {gettext("Machine requested"), {:at, machine.requested_at}},
        {gettext("Pool"), {:external, machine.pool.name}},
        {gettext("Machine type"), type}
      ]
    )
  end

  # Start machine: from `dispatched` to the redemption of the run's code, with
  # Machine started once the machine started, the `machine` step's lines, Started as and
  # the machine log. Its clock counts from the request until `dispatched` arrives.
  defp start_node(%{machine: nil}), do: nil

  defp start_node(%{machine: machine} = preparation) do
    state = start_state(preparation)
    started = machine.started

    entry(
      key: "start",
      kind: :start,
      name: gettext("Start machine"),
      state: state,
      at: started.started_at,
      since: started.started_at || machine.requested_at,
      ended_at: started.ended_at,
      duration_ms: started.duration_ms,
      events:
        if(state == "succeeded" and started.ended_at,
          do: [{gettext("Machine started"), {:at, started.ended_at}}],
          else: []
        ),
      open: start_open?(preparation)
    )
  end

  defp prepare_machine_node([], alive, _going_on),
    do: missing("prepare", gettext("Prepare machine"), alive)

  defp prepare_machine_node(steps, _alive, going_on) do
    group(
      [key: "prepare", kind: :prepare, name: gettext("Prepare machine")],
      Enum.map(steps, &step_node/1),
      going_on
    )
  end

  # A Start session: Prepare the session, its steps in the order they ran; Run the
  # agent; and Save the outputs. The first session's key is `session`, the nth's
  # `session-n`. It and its Run the agent are open while the run is alive, and on a run
  # that ended when a link points inside it (`session_open`).
  defp session_node(place, name, alive, going_on, session_open, wall) do
    key = if place.index == 1, do: "session", else: "session-#{place.index}"
    sequence = place.session && place.session.sequence
    open = if alive or (sequence != nil and sequence == session_open), do: true

    ran =
      [place.join, place.wall | place.extra]
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(&{sequence(&1) || 0, &1.number})
      |> Enum.map(&step_node/1)

    not_ran = [
      if(is_nil(place.join), do: missing("#{key}-join", gettext("Start the agent"), alive)),
      if(wall and is_nil(place.wall),
        do: missing("#{key}-wall", gettext("Start the wall"), alive)
      )
    ]

    prepare =
      group(
        [key: "#{key}-prepare", kind: :prepare_session, name: gettext("Prepare the session")],
        ran ++ not_ran,
        going_on and is_nil(place.session) and ran != []
      )

    group(
      [key: key, kind: :session, name: name, open: open, text: place.end[:words]],
      [
        prepare,
        agent_node(key, place, alive, open),
        outputs_node("#{key}-outputs", place, alive)
        | host_step_nodes(place.after)
      ],
      false
    )
  end

  # The name of each Start session of `places` (`run_list/1`): its workflow's from
  # `workflows`, by the session's number, `:next` for the session that has not started,
  # with the count of that workflow's sessions so far (`Apiary.Runs.Sessions.names/1`).
  defp session_names(places, workflows) do
    names =
      places
      |> Enum.map(&Map.get(workflows, if(&1.session, do: &1.session.session, else: :next)))
      |> Apiary.Runs.Sessions.names()

    Enum.zip_with(places, names, &session_name(&2, &1.index))
  end

  # "Start session: Build", "Start session: Build (2)" for its second session in the run
  # (`name`); "Start session 2" by its place `n` for a session with no workflow.
  defp session_name(nil, n), do: gettext("Start session %{n}", n: n)
  defp session_name(name, _n), do: gettext("Start session: %{session}", session: name)

  # Bring the work item up to date, the host's steps before the first agent session, and
  # Before the run ends, those after the last (`plan/2`), with the key `key`; no row
  # without a step.
  defp host_node(_key, _name, []), do: nil

  defp host_node(key, name, steps),
    do: group([key: key, kind: :host, name: name, open: true], host_step_nodes(steps), false)

  # The host's steps around an agent session in the order they ran, a failed commit or
  # merge with its line (`Apiary.Runs.Preparation.after_line/1`). A failed push or After
  # has none, as in Save the outputs.
  defp host_step_nodes(steps) do
    steps
    |> Enum.sort_by(&{sequence(&1) || 0, &1.number})
    |> Enum.map(&%{step_node(&1) | cause: host_line(&1)})
  end

  defp host_line(%{kind: kind} = step) when kind in @host_kinds, do: Preparation.after_line(step)
  defp host_line(_step), do: nil

  # Run the agent: the session from its start to its exit, Started, Finished, Result and
  # Model, and the session's events. For a run with no session's start at all, from the
  # session's end alone. A missing step while the session has neither.
  defp agent_node(key, %{session: nil, end: nil}, alive, _open),
    do: missing("#{key}-agent", gettext("Run the agent"), alive)

  defp agent_node(key, %{session: nil, end: finished}, alive, _open) do
    row = finished_row(finished, nil, alive)

    entry(
      key: "#{key}-agent",
      kind: :agent,
      name: gettext("Run the agent"),
      state: row.state,
      at: row.at,
      ended_at: row.exited_at,
      duration_ms: row.duration_ms,
      events: finished_events(row)
    )
  end

  defp agent_node(key, %{session: session}, alive, open) do
    row = session_row(session.started_at, session.end, alive)
    finished = finished_row(session.end, row, alive)

    entry(
      key: "#{key}-agent",
      kind: :agent,
      name: gettext("Run the agent"),
      state: row.state,
      at: session.started_at,
      ended_at: finished && finished.exited_at,
      duration_ms: row.duration_ms,
      events: [{gettext("Started"), {:at, session.started_at}} | finished_events(finished)],
      session: session,
      open: open
    )
  end

  defp finished_events(nil), do: []

  defp finished_events(finished) do
    [{gettext("Finished"), {:at, finished.at}}] ++
      if(finished.result != "", do: [{gettext("Result"), finished.result}], else: []) ++
      if(finished.model, do: [{gettext("Model"), {:mono, finished.model}}], else: [])
  end

  # Save the outputs: the versions the session's agent saved and the session's pushes and
  # After, with the key `key`. A new row once one of its steps failed, so it opens on an
  # open page.
  defp outputs_node(key, %{pushes: [], versions: []}, alive),
    do: missing(key, gettext("Save the outputs"), alive)

  defp outputs_node(key, place, _alive) do
    row = outputs_row(%{after_session: place.pushes, outputs: place.versions})

    events =
      if(place.versions != [],
        do: [{gettext("Outputs saved"), {:at, List.first(place.versions).at}}],
        else: []
      ) ++
        for version <- place.versions do
          {{:external, version.type},
           ApiaryWeb.ArtifactComponents.pushed_not_counted(
             gettext("Version %{number}", number: Format.number(version.number)),
             version
           )}
        end

    entry(
      key: if(row.state == "failed", do: "#{key}-failed", else: key),
      kind: :outputs,
      name: gettext("Save the outputs"),
      state: row.state,
      at: row.at,
      ended_at: outputs_end(row),
      duration_ms: row.duration_ms,
      ticking: row.ticking,
      events: events,
      versions: place.versions,
      children:
        place.pushes |> Enum.sort_by(&{sequence(&1) || 0, &1.number}) |> Enum.map(&step_node/1)
    )
  end

  # Stop machine, from what the pool's starter reported (`clean_up/3`): Machine
  # removed, the cause and the time alive, once the machine is gone; else the words of
  # the report or of the wait. A permanent machine's row is Machine stays registered. A
  # missing step for a machine with no report.
  defp remove_node(nil, nil, _alive), do: nil

  defp remove_node(nil, _machine, alive),
    do: missing("remove", gettext("Stop machine"), alive)

  defp remove_node(removed, _machine, _alive) do
    state =
      case removed.kind do
        :gone -> "succeeded"
        :delete_failed -> "failed"
        kind when kind in [:deleting, :waiting] -> "running"
        _none -> "cancelled"
      end

    events =
      if(removed.gone_at, do: [{gettext("Machine removed"), {:at, removed.gone_at}}], else: []) ++
        if(removed.cause, do: [{gettext("Cause"), removed.cause}], else: []) ++
        if removed.alive_ms, do: [{gettext("Alive"), {:duration, removed.alive_ms}}], else: []

    entry(
      key: "remove",
      kind: :remove,
      name: removed.name,
      state: state,
      at: removed.at,
      ended_at: removed.gone_at,
      duration_ms: removed.duration_ms,
      ticking: false,
      events: events,
      text: removed.text,
      clean_up: removed.kind,
      open: false
    )
  end

  @doc "What a row of the preparation calls a step (`Apiary.Runs.Preparation.step_label/1`)."
  @spec step_label(map) :: String.t() | nil
  defdelegate step_label(step), to: Preparation

  # The cause line of the failed step that stopped the run (`cause_what/1`), then the
  # reader's action for the run's end code, where it has one (`Apiary.Runs.Preparation`).
  defp stopped_line(%{stopped: stopped} = preparation) do
    case Map.get(preparation, :action) do
      nil -> cause_what(stopped)
      action -> [cause_what(stopped), " ", action]
    end
  end

  @doc """
  The first sentence of a preparation's cause line (`stopped`'s `what`) as rich text: the
  command in qory's detail in code font, as `npm ci` in "(postCreateCommand: npm ci)".
  A detail with no such command, and a line with no detail, are plain text.
  """
  @spec cause_what(map) :: term()
  def cause_what(%{what: what} = stopped) do
    with detail when is_binary(detail) <- Map.get(stopped, :detail),
         {at, size} <- what |> :binary.matches(detail) |> List.last() do
      rest = at + size

      [
        binary_part(what, 0, at),
        detail_rich(detail),
        binary_part(what, rest, byte_size(what) - rest)
      ]
    else
      _none -> what
    end
  end

  # "hook: command", as qory names a set-up step, has its command in code font.
  defp detail_rich(detail) do
    case Regex.run(~r/\A(\w+): (.+)\z/s, detail) do
      [_detail, hook, command] -> [hook, ": ", {:code, command}]
      nil -> detail
    end
  end

  # A row is open when it appears while it runs or once it failed.
  defp open?(state), do: state in ["running", "failed"]

  # The run's step of the kind `machine`, nil for a run with none or no machine.
  defp machine_step(%{machine: nil}), do: nil
  defp machine_step(%{steps: steps}), do: Enum.find(steps, &(&1.kind == "machine"))

  # Start machine's state: the machine's, from `dispatched` to the redemption, or
  # failed once its `machine` step failed.
  defp start_state(%{machine: nil}), do: nil

  defp start_state(%{machine: machine} = preparation) do
    case machine_step(preparation) do
      %{state: "failed"} -> "failed"
      _other -> machine.started.state
    end
  end

  # Start machine is open when it appears while it or its `machine` step runs, or
  # once either failed.
  defp start_open?(preparation) do
    step = machine_step(preparation)
    open?(start_state(preparation)) or (step != nil and open?(step.state))
  end

  defp helper?(step), do: Map.get(step, :helper, false)

  # The push steps among the steps after the last agent session: a copy has no row.
  defp pushes(preparation),
    do: preparation |> Map.get(:after_session, []) |> Enum.reject(&helper?/1)

  # The run's agent sessions (`Apiary.Runs.Preparation`); for a preparation read without
  # them, the one session from `session_started_at` to `session_end`.
  defp sessions(%{sessions: sessions}), do: sessions
  defp sessions(%{session_started_at: nil}), do: []

  defp sessions(%{session_started_at: at} = preparation),
    do: [%{session: nil, sequence: nil, started_at: at, end: Map.get(preparation, :session_end)}]

  # Each agent session's times, for the heading's time (`run_total/3`), in the order they
  # started: `started`, from its start to its exit (`session_row/3`), and `finished`,
  # from its result to its exit (`finished_row/3`), nil while it has neither a result nor
  # an exit. A run with no session's start at all has one with no `started` when its
  # session ended.
  defp pairs(preparation, alive) do
    case sessions(preparation) do
      [] ->
        case finished_row(Map.get(preparation, :session_end), nil, alive) do
          nil -> []
          row -> [%{index: 1, key: nil, started: nil, finished: row}]
        end

      sessions ->
        for {session, index} <- Enum.with_index(sessions, 1) do
          started = session_row(session.started_at, session.end, alive)

          %{
            index: index,
            key: session.sequence,
            started: started,
            finished: finished_row(session.end, started, alive)
          }
        end
    end
  end

  # Start machine's lines for a run with a step of the kind `machine`, nil without one or
  # for a reader who may not read the run's log: `create machine` first, when the step
  # started no later than the redemption, then the step's lines, numbered after it.
  # `empty` is whether the step has no line, which decides "No output." and the pruned
  # sentence.
  defp start_output(%{machine: nil}), do: nil

  defp start_output(%{machine: machine} = preparation) do
    case machine_step(preparation) do
      %{output: %{lines: step_lines} = output} = step ->
        first = create_line(machine.started, step.started_at)
        shift = &Enum.map(&1, fn line -> %{line | number: line.number + length(first)} end)

        # `create machine` heads the start when the end is cut, else the lines.
        {start, lines} =
          case Map.get(output, :start, []) do
            [] -> {[], first ++ shift.(step_lines)}
            start -> {first ++ shift.(start), shift.(step_lines)}
          end

        output
        |> Map.merge(%{start: start, lines: lines})
        |> Map.put(:empty, step_lines == [])

      _none ->
        nil
    end
  end

  # The time the pool's provider took to make the machine: from `dispatched` to the start
  # of the `machine` step, in seconds to a tenth, the form of the step's lines. The line
  # is left out when the step started after the redemption: its start is then the time
  # `qory run` sent it, not the start of the machine.
  defp create_line(
         %{started_at: %DateTime{} = dispatched, ended_at: %DateTime{} = redeemed},
         %DateTime{} = started
       ) do
    if DateTime.after?(started, redeemed) do
      []
    else
      ms = max(DateTime.diff(started, dispatched, :millisecond), 0)
      seconds = :erlang.float_to_binary(ms / 1000, decimals: 1)

      [
        %{
          number: 1,
          at: dispatched,
          text: gettext("create machine  %{seconds} s", seconds: seconds)
        }
      ]
    end
  end

  defp create_line(_started, _step_started_at), do: []

  # Run the agent spans from a session's start to its exit. Its state is the exit's,
  # paused for an exit at the run's model keys' limit, succeeded for an exit with no state
  # of a step; running while the run is alive with no exit; cancelled once the run ended
  # with none.
  defp session_row(at, finished, alive) do
    exited_at = finished && finished.exited_at

    state =
      cond do
        exited_at -> exit_state(finished)
        alive -> "running"
        true -> "cancelled"
      end

    %{state: state, at: at, duration_ms: exited_at && ms_between(at, exited_at)}
  end

  # A run that paused after it pushed its questions or a proposal ended completed
  # (`Apiary.Runs.Fold.settle/1`), so its last session, if it paused, reads as one that
  # succeeded. An earlier session that paused for its model key, after which the run went
  # on in a later session, stays paused with why in `words` ("usage limit"). A run that
  # paused and is continued keeps its paused sessions.
  defp finished(preparation, "completed") do
    Map.new(preparation, fn
      {:session_end, finished} -> {:session_end, succeeded(finished)}
      {:sessions, sessions} -> {:sessions, finished_sessions(sessions)}
      pair -> pair
    end)
  end

  defp finished(preparation, _run_state), do: preparation

  # A run with a `commit` or a `merge` step that is no longer alive has no host's step
  # after a session running: one with no exit, as one that ran when the run was marked
  # lost, is cancelled, as the session's Run the agent is (`session_row/3`). Any other
  # run's steps keep their state, a push with no exit included.
  defp stopped(preparation, true), do: preparation

  defp stopped(%{after_session: [_ | _]} = preparation, false) do
    if host_steps?(preparation) do
      preparation = with_host_steps(preparation)
      %{preparation | after_session: Enum.map(preparation.after_session, &cancelled/1)}
    else
      preparation
    end
  end

  defp stopped(preparation, false), do: preparation

  defp cancelled(%{state: "running"} = step), do: %{step | state: "cancelled"}
  defp cancelled(step), do: step

  defp succeeded(%{} = finished) do
    if exit_state(finished) == "paused",
      do: Map.merge(finished, %{state: "succeeded", reason: nil}),
      else: finished
  end

  defp succeeded(finished), do: finished

  defp finished_sessions(sessions) do
    {earlier, last} = Enum.split(sessions, -1)

    Enum.map(earlier, &%{&1 | end: paused_words(&1.end)}) ++
      Enum.map(last, &%{&1 | end: succeeded(&1.end)})
  end

  defp paused_words(%{} = finished) do
    if exit_state(finished) == "paused",
      do: Map.put(finished, :words, RunComponents.reason_words(%{reason: finished[:reason]})),
      else: finished
  end

  defp paused_words(finished), do: finished

  defp exit_state(%{state: "paused", reason: reason})
       when reason in ["model_key_limit", "model_key_switch"],
       do: "paused"

  # A pause for any other reason, or none, is no end the contract has: failed, as the run
  # reads it (`Apiary.Runs.Fold.exit_state/2`).
  defp exit_state(%{state: "paused"}), do: "failed"
  # The shape of a pause from a gateway built with qoryai/forager#53 and before #54,
  # which ends a paused run `cancelled`: read as Paused while such gateways run.
  defp exit_state(%{state: "cancelled", reason: "model_key_limit"}), do: "paused"

  defp exit_state(%{state: state}) when state in ["succeeded", "failed", "cancelled"],
    do: state

  defp exit_state(_session_end), do: "succeeded"

  # Finished, from the runtime's result to the session's exit, with the result's words
  # and the model; from the exit alone for a session with no result. Its state is the
  # session's (`session_row/3`). Nil while the session has neither.
  defp finished_row(finished, session, alive) do
    case finished do
      %{} ->
        state =
          cond do
            finished.exited_at && session -> session.state
            finished.exited_at -> exit_state(finished)
            alive -> "running"
            true -> "cancelled"
          end

        %{
          state: state,
          at: finished.result_at || finished.exited_at,
          exited_at: finished.exited_at,
          duration_ms: finished.result_at && ms_between(finished.result_at, finished.exited_at),
          result: result_words(finished),
          model: finished.model
        }

      nil ->
        nil
    end
  end

  # "exit 0 · success · 14 turns · 3 m 49 s · $0.84": what is known of the session's end.
  # An exit code of -1 is no exit status (the Forager contract's
  # `dev.qory.session.exited`), so the words show none.
  defp result_words(finished) do
    exit =
      if is_integer(finished.exit_code) and finished.exit_code != -1,
        do: gettext("exit %{code}", code: finished.exit_code)

    result =
      if finished.result_at, do: RunPageComponents.result_words(finished)

    [exit, result] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
  end

  # Save the outputs: the artifact versions saved, and the steps in `after_session`: the
  # pushes, and a session's After. It starts at the first step's start
  # and ends at the end of the last step; with no step, it spans from the first version
  # pushed to the last. It is failed when a step failed; else running when one runs;
  # else cancelled when one was cancelled; else succeeded. Its duration is nil while a
  # step runs, and when it starts and ends at one moment. Nil with neither.
  defp outputs_row(preparation) do
    steps = pushes(preparation)
    versions = Map.get(preparation, :outputs, [])

    if steps == [] and versions == [] do
      nil
    else
      states = Enum.map(steps, & &1.state)
      ticking = "running" in states

      state =
        cond do
          "failed" in states -> "failed"
          ticking -> "running"
          "cancelled" in states -> "cancelled"
          true -> "succeeded"
        end

      {at, to} =
        case steps do
          [] ->
            {List.first(versions).at, List.last(versions).at}

          steps ->
            ends = steps |> Enum.map(& &1.exited_at) |> Enum.reject(&is_nil/1)

            {steps |> Enum.map(&(&1.started_at || &1.exited_at)) |> earliest(),
             if(ends != [], do: Enum.max(ends, DateTime))}
        end

      %{
        state: state,
        at: at,
        duration_ms: if(not ticking and not same_moment?(at, to), do: ms_between(at, to)),
        ticking: ticking,
        versions: versions,
        steps: steps
      }
    end
  end

  # Stop machine, from the `clean_up/3` value: from the run's end to the starter's
  # `gone` report, with the cause and the machine's time alive, from `dispatched` to that
  # report. Any other report, and the wait for one, show their words and no duration. A
  # permanent machine's row is Machine stays registered, with no time.
  defp removed_row(nil, _machine), do: nil

  defp removed_row(:stays, _machine) do
    %{
      kind: :stays,
      name: gettext("Machine stays registered"),
      text: nil,
      at: nil,
      gone_at: nil,
      duration_ms: nil,
      alive_ms: nil,
      cause: nil
    }
  end

  defp removed_row(clean_up, machine) do
    {kind, gone_at} =
      case clean_up do
        {:report, :gone, at} -> {:gone, at}
        {:report, state, _at} -> {state, nil}
        {:waiting, _due_at} -> {:waiting, nil}
        other -> {other, nil}
      end

    from = machine.ended_at

    %{
      kind: kind,
      name: gettext("Stop machine"),
      text: if(kind != :gone, do: clean_up_text(kind)),
      at: from,
      gone_at: gone_at,
      duration_ms: gone_at && from && ms_between(from, gone_at),
      alive_ms: gone_at && ms_between(machine.started.started_at, gone_at),
      cause: cause_text(machine.removal_cause)
    }
  end

  defp clean_up_text(:deleting), do: gettext("Machine removal requested")
  defp clean_up_text(:delete_failed), do: gettext("Removal failed: the machine still exists")
  defp clean_up_text(:waiting), do: gettext("Waiting for a report")
  defp clean_up_text(:no_report), do: gettext("No removal report")

  defp cause_text(:keep_alive_lost), do: gettext("Machine stopped responding")
  defp cause_text(:run_ended), do: gettext("Run ended")
  defp cause_text(_cause), do: nil

  # The run's time for the heading, over the rows the list shows (`shown`: the machine
  # whose rows are shown, the steps with a row, the sessions and Save the outputs):
  # `%{from: at}` while the run is alive, a clock that counts from the first row's start;
  # `%{ms: ms}` once it has ended, from the first row's start to the end of the last row;
  # `%{}` without a start or an end.
  defp run_total(shown, removed, alive) do
    from = first_at(shown)

    cond do
      is_nil(from) -> %{}
      alive -> %{from: from}
      to = last_end(shown, removed) -> %{ms: ms_between(from, to)}
      true -> %{}
    end
  end

  defp first_at(%{machine: %{queued_at: %DateTime{} = at}}), do: at
  defp first_at(%{machine: %{requested_at: %DateTime{} = at}}), do: at

  defp first_at(shown) do
    Enum.map(shown.steps, &(&1.started_at || &1.exited_at))
    |> Kernel.++(for %{started: %{at: at}} <- shown.pairs, do: at)
    |> Kernel.++(for %{finished: %{at: at}} <- shown.pairs, do: at)
    |> Kernel.++([shown.outputs && shown.outputs.at])
    |> earliest()
  end

  # The end of the last row: the `gone` report, else the latest end among the machine's,
  # the steps', the sessions' and Save the outputs': its last push's, else its last
  # version's.
  defp last_end(_shown, %{gone_at: %DateTime{} = at}), do: at

  defp last_end(shown, _removed) do
    machine = shown.machine

    [
      machine && machine.ended_at,
      machine && machine.started.ended_at,
      outputs_end(shown.outputs)
      | Enum.map(shown.steps, & &1.exited_at) ++ Enum.map(shown.pairs, &pair_end/1)
    ]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      ends -> Enum.max(ends, DateTime)
    end
  end

  defp pair_end(%{finished: %{exited_at: %DateTime{} = at}}), do: at
  defp pair_end(%{finished: %{at: at}}), do: at
  defp pair_end(_pair), do: nil

  defp outputs_end(nil), do: nil

  defp outputs_end(%{steps: steps, versions: versions}) do
    (Enum.map(steps, & &1.exited_at) ++ Enum.map(versions, & &1.at))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      ends -> Enum.max(ends, DateTime)
    end
  end

  defp earliest(times) do
    case Enum.reject(times, &is_nil/1) do
      [] -> nil
      times -> Enum.min(times, DateTime)
    end
  end

  defp ms_between(%DateTime{} = from, %DateTime{} = to),
    do: max(DateTime.diff(to, from, :millisecond), 0)

  defp ms_between(_from, _to), do: nil

  # Whether a row starts and ends at one moment, such as Save the outputs with one version
  # and no push step.
  defp same_moment?(%DateTime{} = at, %DateTime{} = to), do: DateTime.compare(at, to) == :eq
  defp same_moment?(_at, _to), do: false

  attr :id, :string, required: true
  attr :step, :map, required: true
  attr :alive, :boolean, required: true
  attr :pruned_at, :any, default: nil, doc: "when retention deleted the run's log lines"
  attr :open, :boolean, default: nil, doc: "whether the row is open when it appears"
  attr :label, :string, default: nil, doc: "the row's name in place of the step's"
  attr :times, :boolean, default: true, doc: "whether the row shows its start and duration"
  attr :all, :string, default: nil, doc: "the path of the step's whole output"
  slot :inner_block, doc: "what follows the step's output"

  # A step's row: its name came from the run, unless it has a label, and its output is
  # there for a reader who may read the run's log.
  defp step_row(assigns) do
    ~H"""
    <.row
      id={@id}
      state={@step.state}
      name={@label || Preparation.step_name(@step)}
      at={@step.started_at}
      since={@step.started_at}
      alive={@alive}
      duration_ms={@step.duration_ms}
      sent={is_nil(@label)}
      open={@open}
      times={@times}
    >
      <.output
        :if={@step.output}
        id={"#{@id}-output"}
        output={@step.output}
        pruned_at={@pruned_at}
        all={@all}
      />
      {render_slot(@inner_block)}
    </.row>
    """
  end

  attr :id, :string, required: true
  attr :state, :string, required: true
  attr :name, :string, required: true
  attr :at, :any, required: true
  attr :since, :any, default: nil, doc: "when the row's clock starts"
  attr :alive, :boolean, default: false, doc: "whether the run is alive"
  attr :duration_ms, :integer, default: nil
  attr :sent, :boolean, default: false, doc: "whether the name came from the run"
  attr :open, :boolean, default: nil, doc: "whether the row is open when it appears; failed"
  attr :times, :boolean, default: true, doc: "whether the row shows its start and duration"
  slot :inner_block, required: true

  defp row(assigns) do
    assigns =
      assign(assigns,
        ticking: assigns.state == "running" and assigns.alive,
        open: if(is_nil(assigns.open), do: assigns.state == "failed", else: assigns.open)
      )

    ~H"""
    <details
      id={@id}
      class="q-tool q-prep-step"
      data-state={@state}
      open={@open}
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary class="q-hd q-prep-row">
        <.icon name="hero-chevron-right-micro" class="q-chev size-3" />
        <.state_mark state={@state} pulse={@ticking} />
        <span :if={@sent} class="q-k q-prep-name"><.external_text text={@name} /></span>
        <span :if={!@sent} class="q-k q-prep-name">{@name}</span>
        <span class="q-t">
          <span :if={@state == "running"} class="q-running">{gettext("Running")}</span>
          <span class="q-tc1 q-prep-cell"><.clock :if={@times && @at} at={@at} /></span>
          <span class="q-tc2 q-prep-cell">
            <.duration :if={@times && @duration_ms} ms={@duration_ms} class="q-d" />
            <.duration
              :if={@times and @ticking and @since != nil}
              id={"#{@id}-clock"}
              elapsed_seconds={0}
              elapsed_at={@since}
              class="q-d"
            />
          </span>
        </span>
      </summary>
      <div class={["q-xb", @state == "failed" && "q-xb-bad"]}>
        {render_slot(@inner_block)}
      </div>
    </details>
    """
  end

  attr :state, :string, required: true
  attr :pulse, :boolean, default: false

  defp state_mark(assigns) do
    ~H"""
    <%= case @state do %>
      <% "succeeded" -> %>
        <.icon name="hero-check-circle-micro" class="q-prep-ok size-4 self-center" />
        <span class="sr-only">{gettext("Succeeded")}</span>
      <% "failed" -> %>
        <.icon name="hero-x-circle-micro" class="q-prep-bad size-4 self-center" />
        <span class="sr-only">{gettext("Failed")}</span>
      <% "cancelled" -> %>
        <.icon name="hero-minus-circle-micro" class="text-faint size-4 self-center" />
        <span class="sr-only">{gettext("Cancelled")}</span>
      <% "paused" -> %>
        <span class="q-st q-st-paused size-4 justify-center self-center" aria-hidden="true">
          <i></i>
        </span>
        <span class="sr-only">{gettext("Stopped")}</span>
      <% "skipped" -> %>
        <.icon name="hero-no-symbol-micro" class="text-faint size-4 self-center" />
      <% _running -> %>
        <.icon
          name="hero-ellipsis-horizontal-circle-micro"
          class={["q-running size-4 self-center", @pulse && "q-prep-pulse"]}
        />
    <% end %>
    """
  end

  attr :at, :any, required: true

  defp clock(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@at)} title={Format.datetime(@at, seconds: true, zone: true)}>
      {Format.time(@at, seconds: true)}
    </time>
    """
  end

  attr :id, :string, required: true
  attr :output, :map, required: true
  attr :pruned_at, :any, default: nil, doc: "when retention deleted the run's log lines"
  attr :all, :string, default: nil, doc: "the path of the step's whole output"

  # A step's output: its start, the row of the lines between with Show all, and its end
  # (`t:Apiary.Runs.Preparation.output/0`).
  defp output(assigns) do
    assigns =
      assign(assigns,
        empty: Map.get(assigns.output, :empty, assigns.output.lines == []),
        start: Map.get(assigns.output, :start, []),
        hidden: Map.get(assigns.output, :hidden, 0)
      )

    ~H"""
    <div id={@id} class="q-well">
      <.log_lines
        :if={@output.lines != []}
        id={"#{@id}-lines"}
        start={@start}
        lines={@output.lines}
      >
        <%!-- ngettext sets `count` to the bare number: `number` has its separators. --%>
        <:gap :if={@hidden > 0}>
          {ngettext("1 line hidden", "%{number} lines hidden", @hidden,
            number: Format.number(@hidden)
          )}
          <span :if={@all} aria-hidden="true">·</span>
          <a :if={@all} href={@all} target="_blank" rel="noopener">{gettext("Show all")}</a>
        </:gap>
      </.log_lines>
      <p :if={@empty and is_nil(@pruned_at)} class="text-sm text-faint">
        {gettext("No output.")}
      </p>
      <p :if={@empty and @pruned_at} class="text-sm text-faint">
        {gettext(
          "This run's log output was pruned on %{date}, under the workspace's retention. The events and the connections are whole.",
          date: Format.date(@pruned_at)
        )}
      </p>
    </div>
    """
  end

  # The path of the whole output of `step`, plain text in a new tab; none without the
  # run page's path or a step.
  defp all_path(run_path, %{number: number}) when is_binary(run_path),
    do: "#{run_path}/steps/#{number}/output"

  defp all_path(_run_path, _step), do: nil

  attr :id, :string, required: true
  attr :log, :any, required: true

  defp machine_log(%{log: {:ok, text, truncated}} = assigns) do
    shown = last_bytes(text, @machine_log_bytes)

    assigns =
      assign(assigns,
        lines: machine_lines(text, shown),
        truncated: truncated or byte_size(shown) < byte_size(text)
      )

    ~H"""
    <div id={@id} class="q-well">
      <div><span>{gettext("Machine log (instance admins)")}</span></div>
      <p :if={@truncated} class="text-xs text-faint">
        {gettext("The machine log is cut: this is its last part.")}
      </p>
      <.log_lines :if={@lines != []} id={"#{@id}-lines"} lines={@lines} />
    </div>
    """
  end

  defp machine_log(%{log: :none} = assigns) do
    ~H"""
    <p id={@id} class="text-sm text-faint">{gettext("No machine log has arrived.")}</p>
    """
  end

  defp machine_log(%{log: {:deleted, days}} = assigns) do
    assigns = assign(assigns, :days, days)

    ~H"""
    <p id={@id} class="text-sm text-faint">
      {ngettext(
        "Machine logs are kept for %{days} day. This machine has none.",
        "Machine logs are kept for %{days} days. This machine has none.",
        @days,
        days: @days
      )}
    </p>
    """
  end

  defp machine_log(%{log: :unreadable} = assigns) do
    ~H"""
    <p id={@id} class="text-sm text-faint">{gettext("The machine log could not be read.")}</p>
    """
  end

  defp machine_log(assigns), do: ~H""

  # The lines of the end of a machine log, `shown`, numbered in the whole log, `text`. A
  # machine log line has no time. The empty line after the last line feed is no line.
  defp machine_lines(text, shown) do
    skipped = binary_part(text, 0, byte_size(text) - byte_size(shown))
    first = length(:binary.matches(skipped, "\n")) + 1

    shown
    |> String.split("\n")
    |> Enum.with_index(first)
    |> Enum.map(fn {line, n} -> %{number: n, at: nil, text: String.trim_trailing(line, "\r")} end)
    |> then(fn lines ->
      case List.last(lines) do
        %{text: ""} -> Enum.drop(lines, -1)
        _other -> lines
      end
    end)
  end

  attr :id, :string, required: true
  attr :lines, :list, required: true, doc: "`%{number, at, text}` each; `at` may be nil"
  attr :start, :list, default: [], doc: "lines before the gap, as `lines`"
  slot :gap, doc: "the row between `start` and `lines`"

  # A log, each line with its number and its time. A log whose lines have no time, as a
  # machine log's, has no time column; a line with no time in a log with times has an
  # empty cell. The text came from the run or the machine and is untrusted. Each line is
  # keyed by its number, so a live step sends only the lines that changed.
  defp log_lines(assigns) do
    assigns = assign(assigns, :timed, Enum.any?(assigns.start ++ assigns.lines, & &1.at))

    ~H"""
    <div id={@id} class={["q-log", @timed && "q-log-timed"]}>
      <.log_line :for={line <- @start} :key={line.number} line={line} timed={@timed} />
      <p :for={gap <- @gap} class="q-log-gap">{render_slot(gap)}</p>
      <.log_line :for={line <- @lines} :key={line.number} line={line} timed={@timed} />
    </div>
    """
  end

  attr :line, :map, required: true
  attr :timed, :boolean, required: true

  defp log_line(assigns) do
    ~H"""
    <div class="q-log-ln">
      <span class="q-log-n">{@line.number}</span>
      <span :if={@timed} class="q-log-t">
        <time :if={@line.at} datetime={DateTime.to_iso8601(@line.at)}>
          {Format.time(@line.at, tenths: true)}
        </time>
      </span>
      <span class="q-log-x">{ExternalText.lines(@line.text)}</span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :text, :any, required: true, doc: "rich text (`ApiaryWeb.RichText`)"

  defp cause(assigns) do
    ~H"""
    <p id={@id} class="q-prep-cause" role="status"><.rich text={@text} /></p>
    """
  end

  # The last `limit` bytes of `text` at most, starting at a character.
  defp last_bytes(text, limit) when byte_size(text) <= limit, do: text

  defp last_bytes(text, limit),
    do: drop_partial(binary_part(text, byte_size(text) - limit, limit))

  defp drop_partial(<<_::utf8, _::binary>> = text), do: text
  defp drop_partial(<<_byte, rest::binary>>), do: drop_partial(rest)
  defp drop_partial(<<>>), do: ""
end

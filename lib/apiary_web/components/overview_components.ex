defmodule ApiaryWeb.OverviewComponents do
  @moduledoc """
  The components of the workspace overview (`docs/ui.md`, The overviews): the four lists
  (`lists/1`), the fourteen days (`vitals/1`) and Where the work was (`work/1`), as
  graphs or as tables; the empty workspace's box (`onboarding/1`); and the lines of a
  test run, which the workspace's set-up shows too.

  The lists and the graphs draw what Apiary.Overview reads. No stage, workflow or result
  has its name here: all of them come from the workspace's process. One colour has one
  meaning: amber is the agents' work, blue is waiting, red is failed.
  """
  use Phoenix.Component
  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.ArtifactComponents, only: [version_path: 3]
  import ApiaryWeb.BacklogComponents, only: [compact_time: 1]

  import ApiaryWeb.CoreComponents,
    only: [badge: 1, code_block: 1, external_link: 1, listening: 1, steps: 1]

  import QoryUI.Core, only: [button: 1, icon: 1]

  import ApiaryWeb.ExternalText, only: [external_text: 1]
  import ApiaryWeb.RichText

  import ApiaryWeb.RunComponents,
    only: [exit_note: 1, refusal_cause: 1, relative_time: 1, shown_refusal_code: 1]

  import ApiaryWeb.WorkItemComponents, only: [work_item_mark: 1]

  alias Apiary.Accounts.User
  alias Apiary.Artifacts.Type
  alias Apiary.Runs.Preparation
  alias ApiaryWeb.{Format, SourceComponents}

  # Done shows five rows, and up to eight where the lists on the left are longer.
  @done 5
  @done_most 8

  ## The lists

  @doc """
  The four lists: Waiting on you and In progress, and beside them Stopped, where
  something did, and Done. `lists` is Apiary.Overview.lists/2's, nil while it loads.
  """
  attr :scope, :map, required: true
  attr :lists, :any, required: true
  attr :now, DateTime, required: true

  def lists(%{lists: nil} = assigns) do
    ~H"""
    <div id="overview-lists" class="q-ovw" aria-busy="true">
      <section
        :for={{id, name} <- [waiting: gettext("Waiting on you"), done: gettext("Done")]}
        class={["q-blk q-ovw-blk", "q-ovw-#{id}"]}
      >
        <div class="q-band">
          <h2>{name}</h2>
        </div>
        <ul class="q-rows" aria-hidden="true">
          <li :for={_ <- 1..4} class="q-ovw-row"><span class="skeleton q-skel-line w-40"></span></li>
        </ul>
      </section>
    </div>
    """
  end

  def lists(assigns) do
    %{waiting: waiting, progress: progress, stopped: stopped, done: done} = assigns.lists
    shown = Enum.take(done.rows, done_room(waiting, progress, stopped))

    assigns =
      assign(assigns,
        waiting: waiting,
        progress: progress,
        stopped: stopped,
        done: shown,
        more?: done.more? or length(shown) < length(done.rows),
        row: row_height(waiting, progress, stopped, shown),
        work: work_path(assigns.scope)
      )

    ~H"""
    <div id="overview-lists" class="q-ovw">
      <div class="q-ovw-col" style={"--row: #{@row}px"}>
        <.list id="waiting" name={gettext("Waiting on you")}>
          <p :if={@waiting.rows == []} class="q-blk-none">{gettext("Nothing waits")}</p>
          <ul :if={@waiting.rows != []} class="q-rows">
            <li
              :for={row <- @waiting.rows}
              id={"waiting-#{row.work_item.number}"}
              class="q-ovw-row"
            >
              <.item scope={@scope} work_item={row.work_item} />
              <span class="q-ovw-do">
                <.link navigate={ask_path(@scope, row)} class="q-do">{ask(row.ask)}</.link>
              </span>
              <.waited class="q-ovw-when" at={row.since} now={@now} />
            </li>
          </ul>
          <.more
            :if={@waiting.count > length(@waiting.rows)}
            id="waiting-all"
            path={@work <> "?view=you"}
            count={@waiting.count}
          />
        </.list>

        <.list id="progress" name={gettext("In progress")}>
          <p :if={@progress.rows == []} class="q-blk-none">{gettext("Nothing in progress")}</p>
          <ul :if={@progress.rows != []} class="q-rows">
            <li
              :for={row <- @progress.rows}
              id={"progress-#{row.work_item.number}"}
              class="q-ovw-row"
            >
              <.item scope={@scope} work_item={row.work_item} />
              <span class="q-ovw-do q-ovw-at">
                <span>{row.stage}</span><span :if={row.doing}><.doing
                  scope={@scope}
                  work_item={row.work_item}
                  doing={row.doing}
                /></span>
              </span>
              <.waited class="q-ovw-when" at={row.since} now={@now} />
            </li>
          </ul>
          <.more
            :if={@progress.count > length(@progress.rows)}
            id="progress-all"
            path={@work}
            count={@progress.count}
          />
        </.list>
      </div>

      <div class="q-ovw-col">
        <.list :if={@stopped != []} id="stopped" name={gettext("Stopped")}>
          <ul class="q-rows">
            <li
              :for={{row, i} <- Enum.with_index(@stopped)}
              id={"stopped-#{i}"}
              class="q-ovw-row"
            >
              <.subject scope={@scope} subject={row.subject} />
              <span class="q-ovw-do"><.work_item_mark kind={:err} />{why(row.why)}</span>
              <.waited
                :if={row.since}
                class="q-ovw-when"
                at={row.since}
                now={@now}
                seen={match?({:node, _}, row.subject)}
              />
            </li>
          </ul>
        </.list>

        <.list id="done" name={gettext("Done")}>
          <p :if={@done == []} class="q-blk-none">{gettext("Nothing done yet")}</p>
          <ul :if={@done != []} class="q-rows">
            <li :for={row <- @done} id={"done-#{row.work_item.number}"} class="q-ovw-row">
              <.item scope={@scope} work_item={row.work_item} />
              <span :if={row.result} class="q-ovw-do">
                <.result scope={@scope} work_item={row.work_item} result={row.result} />
              </span>
              <span class="q-ovw-when"><.compact_time at={row.at} now={@now} /></span>
            </li>
          </ul>
          <.more :if={@more?} id="done-all" path={@work <> "?view=closed"} />
        </.list>
      </div>
    </div>
    """
  end

  # The heights of the app's rows, bands and gaps, in px, by which the two columns of a
  # wide page end on one line.
  # shortcut: the heights stand here and in app.css; measure them if a row's height varies.
  @band 42
  @row 44
  @tall_row 62
  @more 38
  @gap 20

  # How many rows of Done the lists on the left leave room for.
  defp done_room(waiting, progress, stopped) do
    room = left(waiting, @row) + @gap + left(progress, @row) - right(stopped)
    room |> div(@tall_row) |> max(@done) |> min(@done_most)
  end

  # The height that the rows on the left take so that their column is as long as the right.
  defp row_height(waiting, progress, stopped, done) do
    rows = max(length(waiting.rows) + length(progress.rows), 1)
    fixed = left(waiting, 0) + @gap + left(progress, 0)
    room = right(stopped) + @tall_row * length(done) - fixed
    room |> div(rows) |> max(@row) |> min(60)
  end

  defp left(%{rows: []}, _row), do: @band + 48

  defp left(%{rows: rows, count: count}, row),
    do: @band + row * length(rows) + if(count > length(rows), do: @more, else: 0)

  # The right column without Done's rows.
  defp right([]), do: @band + @more
  defp right(stopped), do: @band + @tall_row * length(stopped) + @gap + right([])

  attr :id, :string, required: true
  attr :name, :string, required: true
  slot :inner_block, required: true

  defp list(assigns) do
    ~H"""
    <section
      id={"overview-#{@id}"}
      class={["q-blk q-ovw-blk", "q-ovw-#{@id}"]}
      aria-labelledby={"overview-#{@id}-h"}
    >
      <div class="q-band">
        <h2 id={"overview-#{@id}-h"}>{@name}</h2>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :path, :string, required: true
  attr :count, :integer, default: nil

  defp more(assigns) do
    ~H"""
    <.link id={@id} navigate={@path} class="q-more">
      {if @count,
        do: gettext("Show all %{size}", size: Format.number(@count)),
        else: gettext("Show all")}<.icon name="hero-arrow-right-micro" class="size-3.5" />
    </.link>
    """
  end

  attr :scope, :map, required: true
  attr :work_item, :map, required: true

  # A work item's title and number, or the number alone where the title has nothing to show,
  # with the Work items list's mark of a test one.
  defp item(assigns) do
    ~H"""
    <.link navigate={work_path(@scope, @work_item)} class="q-ovw-ttl" phx-no-format><b :if={title(@work_item)}><.external_text text={@work_item.title} /></b><span class="q-ovw-no"><%= if title(@work_item) do %>&nbsp;<% end %>#{@work_item.number}</span><.badge :if={@work_item[:test]} class="q-ovw-test">{gettext("Test")}</.badge></.link>
    """
  end

  defp title(work_item), do: Apiary.ExternalText.present(work_item.title)

  attr :scope, :map, required: true
  attr :subject, :any, required: true

  defp subject(%{subject: {:work_item, work_item}} = assigns) do
    assigns = assign(assigns, :work_item, work_item)
    ~H"<.item scope={@scope} work_item={@work_item} />"
  end

  defp subject(%{subject: {kind, subject}} = assigns) do
    assigns =
      assign(assigns, name: subject.name, path: subject_path(assigns.scope, kind, subject))

    ~H"""
    <.link :if={@path} navigate={@path} class="q-ovw-ttl"><b>{@name}</b></.link>
    <span :if={!@path} class="q-ovw-ttl"><b>{@name}</b></span>
    """
  end

  # A machine's page, and the organisation's Model provider keys, for one who may open it.
  defp subject_path(scope, :node, node) do
    if Apiary.Access.can?(scope, :"node.read", scope.workspace),
      do: ~p"/#{scope.organisation}/#{scope.workspace}/machines/#{node}"
  end

  defp subject_path(scope, :provider, _provider) do
    if Apiary.Access.can?(scope, :"connection.read", scope.organisation),
      do: ~p"/#{scope.organisation}/settings/model-providers"
  end

  attr :scope, :map, required: true
  attr :work_item, :map, required: true
  attr :result, :map, required: true

  # What a work item made, or waits for at a gate: a version of an output, by its type's
  # name, or a change request, by what its integration calls it.
  defp result(%{result: %{artifact: %{}}} = assigns) do
    ~H"""
    <.link
      navigate={version_path(@scope, @work_item.number, @result.artifact.version_id)}
      class="q-do"
    >
      {gettext("%{output}, version %{number}",
        output: @result.artifact.type |> Type.words() |> String.capitalize(),
        number: number(@result.artifact.number)
      )}
    </.link>
    """
  end

  defp result(assigns) do
    ~H"""
    <.external_link href={@result.url} class="q-do">
      {SourceComponents.change_request_label(@result.noun)}
      <.external_text :if={@result.label} text={@result.label} />
    </.external_link>
    """
  end

  defp work_path(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/work"
  defp work_path(scope, work_item), do: work_path(scope) <> "/#{work_item.number}"

  defp ask_path(scope, %{ask: {:answer, _}, work_item: work_item}),
    do: work_path(scope, work_item) <> "/questions"

  defp ask_path(scope, %{work_item: work_item}), do: work_path(scope, work_item)

  # A workspace with no process has no stage to name.
  defp ask({:approve, nil}), do: gettext("Approve")
  defp ask({:decide, nil}), do: gettext("Decide")
  defp ask({:add, nil}), do: gettext("Add what is missing")
  defp ask({:approve, stage}), do: gettext("Approve %{stage}", stage: stage)
  # The file of the questions cannot be read now, so there is no number.
  defp ask({:answer, nil}), do: gettext("Answer questions")

  defp ask({:answer, n}),
    do: ngettext("Answer %{number} question", "Answer %{number} questions", n, number: number(n))

  defp ask({:decide, stage}), do: gettext("Decide on %{stage}", stage: stage)
  defp ask({:add, stage}), do: gettext("Add what %{stage} needs", stage: stage)

  attr :scope, :map, required: true
  attr :work_item, :map, required: true
  attr :doing, :any, required: true

  defp doing(%{doing: {:result, result}} = assigns) do
    assigns = assign(assigns, :result, result)
    ~H"<.result scope={@scope} work_item={@work_item} result={@result} />"
  end

  defp doing(assigns), do: ~H"{doing_words(@doing)}"

  defp doing_words({:workflow, name}), do: name
  defp doing_words(:queued), do: gettext("Queued")

  defp doing_words({:member, user}),
    do: gettext("with %{name}", name: User.short_name(user.email))

  defp why(:paused), do: gettext("Paused: a problem in Qory")
  defp why({:no_machine, nil}), do: gettext("No machine")
  defp why({:no_machine, stage}), do: gettext("No machine can start %{stage}", stage: stage)
  defp why(:sign_in), do: gettext("Needs a new sign-in")
  defp why(:new_key), do: gettext("Needs a new key")

  defp why({:waits, n}),
    do: ngettext("%{number} work item waits", "%{number} work items wait", n, number: number(n))

  attr :at, DateTime, required: true
  attr :now, DateTime, required: true
  attr :seen, :boolean, default: false, doc: "whether `at` is when a machine was last seen"
  attr :class, :string, default: nil

  # How long something waits, runs or stands still: "15 min", "18 h", "2 d".
  defp waited(assigns) do
    minutes = assigns.now |> DateTime.diff(assigns.at, :minute) |> max(1)

    time =
      cond do
        minutes < 60 -> unit(:min, number(minutes))
        minutes < 1440 -> unit(:h, number(div(minutes, 60)))
        true -> unit(:d, number(div(minutes, 1440)))
      end

    assigns = assign(assigns, :time, time)

    ~H"""
    <time class={@class} datetime={DateTime.to_iso8601(@at)} title={Format.time_ago(@at, @now)}>
      {if @seen, do: gettext("Last seen %{time} ago", time: @time), else: @time}
    </time>
    """
  end

  ## The fourteen days

  @doc """
  The fourteen days: Cost, Runs, Done and Time to done, each with its figure and a column
  a day on the same days; with `table?`, one table of the days in place of the columns.
  `days` is Apiary.Overview.days/3's, nil while it loads. `items?` false, for a
  workspace with no work items, leaves out what counts them. A day of Cost or Runs opens
  that day's runs, a day of the others the closed work items.
  """
  attr :scope, :map, required: true
  attr :days, :any, required: true
  attr :items?, :boolean, default: true
  attr :table?, :boolean, default: false

  def vitals(%{days: nil} = assigns) do
    ~H"""
    <div class="q-blk q-vits" aria-busy="true">
      <section :for={_ <- 1..if(@items?, do: 4, else: 2)} class="q-vit" aria-hidden="true">
        <span class="skeleton q-skel-line w-16"></span>
        <div class="q-vit-fig"><span class="skeleton q-skel-v"></span></div>
        <div class="q-vit-plot"></div>
      </section>
    </div>
    """
  end

  def vitals(assigns) do
    %{days: days} = totals = assigns.days
    runs = work_runs_path(assigns.scope)
    of_day = &(runs <> "?" <> URI.encode_query(from: &1.date, to: &1.date))
    closed = fn _day -> work_path(assigns.scope) <> "?view=closed" end

    assigns =
      assign(assigns,
        totals: totals,
        rows: days,
        ok: Enum.map(days, &Map.put(&1, :ok, &1.runs - &1.failed)),
        of_day: of_day,
        closed: closed,
        span: spans(totals.agents, totals.waiting, totals.to_done)
      )

    ~H"""
    <div class={["q-blk q-vits", !@items? && "q-vits-two"]}>
      <.vital
        id="cost"
        name={gettext("Cost")}
        figure={money(@totals.cost)}
        days={@rows}
        parts={[{:cost, "agents"}]}
        show={fn day -> [money(day.cost)] end}
        always?
        path={@of_day}
        table?={@table?}
        note={cost_note(@totals)}
      >
        <li :if={@totals.cost}>
          {gettext("%{cost} a day", cost: money(Decimal.div(@totals.cost, length(@rows))))}
        </li>
        <li :if={@items? and @totals.cost_per_done}>
          {gettext("%{cost} per work item done", cost: money(@totals.cost_per_done))}
        </li>
      </.vital>
      <.vital
        id="runs"
        name={gettext("Runs")}
        figure={number(@totals.runs)}
        days={@ok}
        parts={[{:failed, "failed"}, {:ok, "agents"}]}
        show={fn day -> [runs(day.runs) | failed(day.failed)] end}
        peak={&number(&1.runs)}
        path={@of_day}
        table?={@table?}
      >
        <li>{gettext("%{runs} a day", runs: a_day(@totals.runs / length(@rows)))}</li>
        <li :if={@totals.failed > 0}>
          <i class="q-key q-fill-failed"></i>{gettext("%{number} failed",
            number: number(@totals.failed)
          )}
        </li>
      </.vital>
      <.vital
        :if={@items?}
        id="done-days"
        name={gettext("Done")}
        figure={number(@totals.done)}
        days={@rows}
        parts={[{:done, "agents"}]}
        show={fn day -> [number(day.done)] end}
        path={@closed}
        table?={@table?}
        least={3}
      />
      <.vital
        :if={@items?}
        id="to-done"
        name={gettext("Time to done")}
        figure={@span.total}
        days={@rows}
        parts={[{:agents, "agents"}, {:waiting, "waiting"}]}
        show={&span_lines/1}
        path={@closed}
        table?={@table?}
      >
        <li :if={@totals.to_done}>
          <i class="q-key q-fill-agents"></i>{gettext("Agents %{time}", time: @span.agents)}
        </li>
        <li :if={@totals.to_done}>
          <i class="q-key q-fill-waiting"></i>{gettext("Waiting %{time}", time: @span.waiting)}
        </li>
      </.vital>
      <.days_table :if={@table?} days={@rows} items?={@items?} />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :figure, :string, required: true
  attr :days, :list, required: true
  attr :parts, :list, required: true, doc: "from the baseline up: `{key, colour}`"
  attr :show, :any, required: true, doc: "a day's lines: a text, or `{text, colour}`"
  attr :always?, :boolean, default: false, doc: "`show` for a day with no column too, not None"

  attr :peak, :any, default: nil, doc: "the highest day's value; its first line by default"
  attr :path, :any, required: true, doc: "what a day opens"
  attr :table?, :boolean, required: true
  attr :least, :integer, default: 0, doc: "the smallest top of the scale"
  attr :note, :string, default: nil
  slot :inner_block

  defp vital(assigns) do
    height = fn day -> Enum.sum_by(assigns.parts, fn {key, _colour} -> size(day[key]) end) end
    heights = Enum.map(assigns.days, height)
    top = Enum.max(heights)

    assigns =
      assign(assigns,
        columns: Enum.zip([assigns.days, heights, 0..(length(heights) - 1)]),
        last: length(heights) - 1,
        scale: max(top, assigns.least),
        # A highest day of one run or one work item says nothing that the figure doesn't.
        peak_at: if(top != 1, do: Enum.find_index(heights, &(&1 == top))),
        peak: assigns.peak || (&hd(assigns.show.(&1)))
      )

    ~H"""
    <section id={"overview-#{@id}"} class="q-vit" aria-labelledby={"overview-#{@id}-h"}>
      <h3 id={"overview-#{@id}-h"}>{@name}</h3>
      <div class="q-vit-fig">
        <strong>{@figure}</strong>
        <ul :if={@inner_block != []}>{render_slot(@inner_block)}</ul>
      </div>
      <div
        :if={!@table?}
        class="q-vit-plot"
        role="group"
        aria-labelledby={"overview-#{@id}-h"}
      >
        <.link
          :for={{day, height, i} <- @columns}
          id={"overview-#{@id}-#{day.date}"}
          navigate={@path.(day)}
          class={["q-vit-day", i == @last && "q-vit-today"]}
          tabindex={if i == @last, do: "0", else: "-1"}
          {tip(day_name(day, i == @last), if(height > 0 or @always?, do: @show.(day), else: [gettext("None")]))}
        >
          <span :if={height > 0} class="q-vit-col" style={"height: #{percent(height, @scale)}%"}>
            <em :if={i == @peak_at}>{@peak.(day)}</em>
            <i
              :for={{key, colour} <- Enum.reverse(@parts)}
              :if={size(day[key]) > 0}
              class={"q-fill-#{colour}"}
              style={"flex-grow: #{size(day[key])}"}
            ></i>
          </span>
        </.link>
      </div>
      <div :if={!@table?} class="q-vit-ax">
        <span>{Format.short_date(hd(@days).date)}</span><span>{gettext("Today")}</span>
      </div>
      <p :if={@note} class="q-vit-note">{@note}</p>
    </section>
    """
  end

  attr :days, :list, required: true
  attr :items?, :boolean, required: true

  defp days_table(assigns) do
    ~H"""
    <div
      id="overview-days-table"
      class="q-ovw-table"
      tabindex="0"
      role="region"
      aria-label={gettext("Last 14 days")}
    >
      <table class="table">
        <thead>
          <tr>
            <th scope="col">{gettext("Day")}</th>
            <th scope="col" class="q-num">{gettext("Cost")}</th>
            <th scope="col" class="q-num">{gettext("Runs")}</th>
            <th scope="col" class="q-num">{gettext("Failed")}</th>
            <th :if={@items?} scope="col" class="q-num">{gettext("Done")}</th>
            <th :if={@items?} scope="col" class="q-num">{gettext("Time to done")}</th>
            <th :if={@items?} scope="col" class="q-num">{gettext("Agents")}</th>
            <th :if={@items?} scope="col" class="q-num">{gettext("Waiting")}</th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={{day, i} <- Enum.with_index(@days, 1)}
            id={"overview-day-#{day.date}"}
          >
            <th scope="row">{day_name(day, i == length(@days))}</th>
            <td class="q-num">{money(day.cost)}</td>
            <td class="q-num">{number(day.runs)}</td>
            <td class="q-num">{number(day.failed)}</td>
            <td :if={@items?} class="q-num">{number(day.done)}</td>
            <td :if={@items?} class="q-num">{day_spans(day).total}</td>
            <td :if={@items?} class="q-num">{day_spans(day).agents}</td>
            <td :if={@items?} class="q-num">{day_spans(day).waiting}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp day_name(_day, true), do: gettext("Today")
  defp day_name(day, false), do: Format.short_date(day.date)

  # A mark's words, for the tooltip (`data-tip`, which the `OverviewGraphs` hook shows) and
  # for a screen reader: its name, and its lines, each a text or `{text, colour}`.
  defp tip(name, lines) do
    lines = Enum.map(lines, &if(is_tuple(&1), do: Tuple.to_list(&1), else: [&1, nil]))

    %{
      "data-tip" => Jason.encode!([name, lines]),
      "aria-label" => Enum.join([name <> ":" | Enum.map(lines, &hd/1)], " ")
    }
  end

  defp cost_note(%{cost: nil, without_cost: []}), do: nil
  defp cost_note(%{without_cost: []}), do: gettext("At API prices.")

  defp cost_note(%{without_cost: programs}) do
    # shortcut: "and" between more than two programs reads long; a list where that happens.
    gettext("At API prices, without %{runs}.",
      runs:
        Enum.map_join(programs, gettext(" and "), fn %{program: name, runs: n} ->
          ngettext("%{number} %{program} run", "%{number} %{program} runs", n,
            number: number(n),
            program: name
          )
        end)
    )
  end

  defp failed(0), do: []
  defp failed(n), do: [{gettext("%{number} failed", number: number(n)), "failed"}]

  defp runs(n), do: ngettext("%{number} run", "%{number} runs", n, number: number(n))

  defp span_lines(day) do
    span = day_spans(day)

    [
      span.total,
      {gettext("Agents %{time}", time: span.agents), "agents"},
      {gettext("Waiting %{time}", time: span.waiting), "waiting"}
    ]
  end

  defp day_spans(%{agents: agents, waiting: waiting}),
    do: spans(agents, waiting, agents && waiting && agents + waiting)

  ## Where the work was

  @doc """
  Where the work was: a bar for each stage in the process's order, then for each process
  that starts by itself, then for each stage that was taken out, with a segment for each
  workflow, the longest first. `by` is what the length means, `"time"`, `"runs"` or
  `"cost"`; with `table?`, a table with all three. `work` is Apiary.Overview.work/3's,
  and with no run there is no block. A segment opens the runs of its workflow from `from` to `to`.

  Each workflow's name is there twice, inside its segment and behind the bar, and hidden:
  the `OverviewGraphs` hook shows the one that fits.
  """
  attr :scope, :map, required: true
  attr :work, :list, required: true
  attr :from, Date, required: true
  attr :to, Date, required: true
  attr :by, :string, required: true
  attr :table?, :boolean, default: false

  def work(assigns) do
    if Enum.any?(assigns.work, &(&1.runs > 0)), do: work_block(assigns), else: ~H""
  end

  defp work_block(assigns) do
    {key, show} = measure(assigns.by)

    rows =
      for row <- assigns.work do
        flows =
          row.workflows
          |> Enum.filter(&(size(&1[key]) > 0))
          |> Enum.sort_by(&size(&1[key]), :desc)

        %{row | workflows: flows}
        |> Map.put(:size, size(row[key]))
        |> Map.put(:sum, show.(row[key]))
      end

    top = rows |> Enum.map(& &1.size) |> Enum.max()

    # The room behind the longest bars for their figures.
    reserve =
      for(row <- rows, row.size >= top * 0.9, do: String.length(row.sum))
      |> Enum.max()
      |> then(&(12 + 9 * &1))

    assigns =
      assign(assigns,
        rows: Enum.with_index(rows),
        # The first process and the first stage taken out have a space above them.
        starts: [
          Enum.find_index(rows, &(&1.kind == :process)),
          Enum.find_index(rows, &(&1.kind == :removed))
        ],
        top: top,
        reserve: reserve,
        key: key,
        show: show
      )

    ~H"""
    <section id="overview-work" class="q-blk q-wk" aria-labelledby="overview-work-h">
      <div class="q-band">
        <h2 id="overview-work-h">{gettext("Where the work was")}</h2>
        <span class="q-grow"></span>
        <div :if={!@table?} class="q-seg" role="group" aria-labelledby="overview-work-h">
          <button
            :for={
              {by, name} <- [
                {"time", gettext("Time")},
                {"runs", gettext("Runs")},
                {"cost", gettext("Cost")}
              ]
            }
            id={"overview-work-by-#{by}"}
            type="button"
            phx-click="work_by"
            phx-value-by={by}
            aria-pressed={to_string(@by == by)}
          >
            {name}
          </button>
        </div>
      </div>
      <.work_table :if={@table?} work={@work} />
      <ul :if={!@table?} class="q-wk-rows" style={"--sum: #{@reserve}px"}>
        <li
          :for={{row, i} <- @rows}
          id={"overview-work-#{row.key}"}
          class={["q-wk-row", i > 0 && i in @starts && "q-wk-next"]}
        >
          <span class="q-wk-name">
            {row.name}<small :if={row.kind == :removed}>{gettext("removed")}</small>
          </span>
          <div class="q-wk-line" style={"--w: #{ratio(row.size, @top)}"}>
            <div :if={row.workflows != []} class="q-wk-bar">
              <.link
                :for={flow <- row.workflows}
                id={"overview-work-#{row.key}-#{flow.id}"}
                navigate={flow_path(@scope, flow, @from, @to)}
                class="q-wk-seg q-fill-agents"
                style={"flex-grow: #{size(flow[@key])}"}
                {tip(flow_name(flow), [hours(flow.seconds), runs(flow.runs), money(flow.cost)])}
              >
                <.flow_words :if={named?(row)} row={row} flow={flow} value={@show.(flow[@key])} />
              </.link>
            </div>
            <b class="q-wk-sum">{row.sum}</b>
            <span :if={named?(row)} class="q-wk-tail" aria-hidden="true">
              <.flow_words
                :for={flow <- row.workflows}
                row={row}
                flow={flow}
                value={@show.(flow[@key])}
              />
            </span>
          </div>
        </li>
      </ul>
    </section>
    """
  end

  attr :row, :map, required: true
  attr :flow, :map, required: true
  attr :value, :string, required: true

  # A workflow's name and figure. The one workflow of a stage has the stage's figure, so it
  # shows its name alone.
  defp flow_words(assigns) do
    ~H"""
    <span hidden>{flow_name(@flow)}<small :if={match?([_, _ | _], @row.workflows)}>{@value}</small></span>
    """
  end

  # The one workflow of a process that starts by itself has its name at the left already.
  defp named?(%{kind: :process, workflows: [_]}), do: false
  defp named?(_row), do: true

  defp flow_name(flow), do: flow.name || flow.id

  attr :work, :list, required: true

  defp work_table(assigns) do
    ~H"""
    <div
      id="overview-work-table"
      class="q-ovw-table"
      tabindex="0"
      role="region"
      aria-labelledby="overview-work-h"
    >
      <table class="table">
        <thead>
          <tr>
            <th scope="col">{gettext("Stage")}</th>
            <th scope="col">{gettext("Workflow")}</th>
            <th scope="col" class="q-num">{gettext("Time")}</th>
            <th scope="col" class="q-num">{gettext("Runs")}</th>
            <th scope="col" class="q-num">{gettext("Cost")}</th>
          </tr>
        </thead>
        <tbody :for={row <- @work}>
          <tr id={"overview-work-row-#{row.key}"} class="q-hot">
            <th scope="row">
              {row.name}<small :if={row.kind == :removed} class="q-ovw-gone">{gettext("removed")}</small>
            </th>
            <td>{if match?([_], row.workflows) and named?(row), do: flow_name(hd(row.workflows))}</td>
            <.measures of={row} />
          </tr>
          <%!-- The one workflow of a stage stands in the stage's row. --%>
          <tr :for={flow <- row.workflows} :if={match?([_, _ | _], row.workflows)}>
            <td></td>
            <td>{flow_name(flow)}</td>
            <.measures of={flow} />
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :of, :map, required: true

  defp measures(assigns) do
    ~H"""
    <td class="q-num">{hours(@of.seconds)}</td>
    <td class="q-num">{number(@of.runs)}</td>
    <td class="q-num">{money(@of.cost)}</td>
    """
  end

  defp measure("runs"), do: {:runs, &number/1}
  defp measure("cost"), do: {:cost, &money/1}
  defp measure(_time), do: {:seconds, &hours/1}

  defp work_runs_path(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/runs"

  defp flow_path(scope, flow, from, to),
    do: work_runs_path(scope) <> "?" <> URI.encode_query(workflow: flow.id, from: from, to: to)

  ## Figures

  # A mark's size for the browser: a cost comes as a decimal, and one with none is nothing.
  defp size(nil), do: 0
  defp size(%Decimal{} = n), do: Decimal.to_float(n)
  defp size(n), do: n

  defp percent(n, top), do: Float.round(n / top * 100, 2)

  defp ratio(_n, top) when top == 0, do: 0
  defp ratio(n, top), do: Float.round(n / top, 5)

  defp number(n), do: Format.number(n)

  # "$1,250", "$8.40", "$0.0042", "$0" where the cost reported is nought, and "–" where no run
  # reported one.
  defp money(nil), do: "–"
  defp money(%Decimal{coef: 0}), do: "$0"

  defp money(%Decimal{} = cost) do
    digits =
      cond do
        Decimal.compare(cost, 10) != :lt or Decimal.integer?(cost) -> 0
        Decimal.compare(cost, "0.01") == :lt -> 4
        true -> 2
      end

    "$" <> Format.number(cost, digits: digits)
  end

  defp a_day(n) when n > 0 and n < 1, do: Format.number(n, digits: 1)
  defp a_day(n), do: number(round(n))

  # The agents' time: "38 h", "2.6 h", "30 min", and "–" for none.
  defp hours(0), do: "–"

  defp hours(seconds) when seconds < 60,
    do: gettext("%{number} s", number: number(round(seconds)))

  defp hours(seconds) do
    case round(seconds / 60) do
      minutes when minutes < 60 ->
        unit(:min, number(minutes))

      _ ->
        tenths = round(seconds / 360)
        unit(:h, Format.number(tenths / 10, digits: min(rem(tenths, 10), 1)))
    end
  end

  # A time to done and its two parts, one decimal below 100. In one unit the parts as they
  # are shown add up to the total as it is shown: Waiting is what is left of it.
  defp spans(agents, waiting, total) when is_nil(agents) or is_nil(waiting) or is_nil(total),
    do: %{agents: "–", waiting: "–", total: "–"}

  defp spans(agents, waiting, total) do
    [agents, waiting, total] = Enum.map([agents, waiting, total], &span/1)

    waiting =
      case {agents, waiting, total} do
        {{a, unit}, {_, unit}, {t, unit}} -> {t - a, unit}
        _ -> waiting
      end

    %{agents: span_text(agents), waiting: span_text(waiting), total: span_text(total)}
  end

  # In tenths of the largest unit it fills; a minute has none.
  defp span(seconds) when seconds < 3600, do: {round(seconds / 60) * 10, :min}
  defp span(seconds) when seconds < 86_400, do: {round(seconds / 360), :h}
  defp span(seconds), do: {round(seconds / 8640), :d}

  defp span_text({tenths, :min}), do: unit(:min, number(div(tenths, 10)))
  defp span_text({tenths, unit}), do: unit(unit, tenth(tenths))

  # The words are the Backlog's, which have one form for every number.
  defp unit(:min, n), do: ngettext("%{number} min", "%{number} min", 2, number: n)
  defp unit(:h, n), do: ngettext("%{number} h", "%{number} h", 2, number: n)
  defp unit(:d, n), do: ngettext("%{number} d", "%{number} d", 2, number: n)

  defp tenth(tenths), do: Format.number(tenths / 10, digits: if(tenths < 1000, do: 1, else: 0))

  ## The empty workspace

  @doc """
  The empty workspace's one box, with the state of each step read from the record: step 1
  ticks on a node or pool, step 2 on a key of one (every key the list holds is active),
  step 3 on the first run; a key's `last_used_at` changes step 3's words. Step 2,
  "Connect it", is the two ways a node or pool gets its key: a command run on the machine,
  or a key generated in the browser. While it is current, it names `target`, the newest
  node or pool with no active key, and the panel asks a reader who may connect it
  (`may_key`) how, with the two ways as rows, the one for its kind first and primary (a node:
  Get the command; a pool: Generate a key). Get the command makes the command in place
  (the caller's `get_command` event): `command`, once got, is shown in the panel, with
  Copy, until when it works, and that the box waits for the machine; for a target whose
  choice leads to a gateway (`through`), the notice that its runs go through it above the
  command, which carries `--via` and the gateway's URL, and the line on a private
  certificate authority under it, as on the command's page. Anyone else reads who
  connects it. `landed` is the first run while the page is open; the box leaves at the
  next navigation. `box={false}`, for a reader not shown the nodes (`node.read`; an
  edition may hide them), leaves the box out, and "No runs yet" stands in its place.
  """
  attr :id, :string, default: "onboarding"

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :nodes, :integer, required: true, doc: "how many nodes and node pools are in use"

  attr :keys, :list,
    required: true,
    doc: "the keys of the workspace's nodes in use, not revoked, each with its node, newest first"

  attr :may_add, :boolean, required: true, doc: "whether the reader may add a node"

  attr :may_set_limit, :boolean,
    default: false,
    doc:
      "whether the reader may set a pool's limit (`node.set_limit`), which adding a pool needs too"

  attr :target, :any,
    default: nil,
    doc: "the newest node or pool in use that holds no active key, or nil"

  attr :may_key, :boolean,
    default: false,
    doc: "whether the reader may connect `target`: add a key and make its enrolment code"

  attr :command, :any,
    default: nil,
    doc:
      "the command got for `target`, shown once: `%{code: fun, expires_at: at}`, the code in a function, or nil"

  attr :server, :string, required: true, doc: "this server's address, for the command"

  attr :through, :any,
    default: nil,
    doc: "the gateway `target`'s choice leads to (`Apiary.Gateways.chosen/1`), or nil"

  attr :through_connected, :boolean,
    default: false,
    doc: "whether `through` holds an active access key"

  attr :landed, :any, default: nil, doc: "the first run, once it has landed under the reader"

  attr :box, :boolean,
    default: true,
    doc: "whether the box is shown: false for a reader not shown the nodes"

  def onboarding(assigns) do
    used =
      assigns.keys
      |> Enum.filter(& &1.last_used_at)
      |> Enum.max_by(& &1.last_used_at, DateTime, fn -> nil end)

    current =
      cond do
        assigns.landed -> 4
        assigns.keys != [] -> 3
        assigns.nodes > 0 -> 2
        true -> 1
      end

    assigns =
      assign(assigns,
        used: used,
        current: current,
        asks: current == 2 and assigns.target != nil and assigns.may_key,
        ways: key_ways(assigns.target),
        target_path: target_path(assigns.scope, assigns.target)
      )

    ~H"""
    <section :if={@box} id={@id} class="q-onb" aria-labelledby={"#{@id}-h"} data-step={@current}>
      <div class="q-onb-steps">
        <h2 id={"#{@id}-h"}>{gettext("Send your first run")}</h2>
        <p :if={@current == 1} class="q-onb-lead">
          {gettext("Nothing has posted to this workspace yet. A machine posts once it is connected.")}
        </p>
        <p :if={@current > 1} class="q-onb-lead">
          {gettext(
            "A machine or pool is connected once it has a key. Qory Apiary keeps only the key's public half."
          )}
        </p>
        <.steps current={@current} class="my-5">
          <:step title={gettext("Add a machine")}>
            {if @may_set_limit,
              do: gettext("One per machine, or a pool of machines that share one key."),
              else: gettext("One per machine.")}
          </:step>
          <:step title={gettext("Connect it")}>
            {pgettext(
              "plain",
              "Run one command on the machine, or generate a key for a CI or another system."
            )}
          </:step>
          <:step title={gettext("See runs here")}>
            {if @used,
              do:
                gettext("The machine has verified with its key. The first run it starts lands here."),
              else:
                gettext("From the first post on, every run of that machine lands in this workspace.")}
          </:step>
        </.steps>
        <div :if={@current == 1 and @may_add} class="flex flex-wrap gap-2">
          <.button
            id={"#{@id}-new-node"}
            variant="primary"
            navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/machines/new"}
            class="max-[479px]:w-full"
          >
            <.icon name="hero-server" class="size-4" /> {gettext("New machine")}
          </.button>
          <.button
            :if={@may_set_limit}
            id={"#{@id}-new-pool"}
            navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/machines/new-pool"}
            class="max-[479px]:w-full"
          >
            <.icon name="hero-server-stack" class="size-4" /> {gettext("New pool")}
          </.button>
        </div>
        <p :if={@current == 1 and !@may_add} id={"#{@id}-members"} class="text-[13px]/5 text-muted">
          {gettext("An owner or admin adds machines and connects them.")}
        </p>
        <p :if={@asks} id={"#{@id}-target"} class="text-[13px]/5">
          <.rich text={
            rich_gettext("%{node} has no key yet.",
              node: {:link, @target_path, @target.name, "q-link font-medium"}
            )
          } />
        </p>
        <p
          :if={(@current == 2 and @target) && !@may_key}
          id={"#{@id}-members-key"}
          class="text-[13px]/5 text-muted"
        >
          {gettext("An owner or admin connects %{node}.", node: @target.name)}
        </p>
        <.button
          :if={@current == 3 or (@current == 2 and !@asks)}
          id={"#{@id}-nodes"}
          navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/machines"}
          class="max-[479px]:w-full"
        >
          {gettext("Go to Machines")}
        </.button>
        <p :if={@landed} id={"#{@id}-landed"} class="q-landed">
          <.icon name="hero-check-micro" class="size-4" /> {gettext("The first run has landed.")}
          <.link
            navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/runs/#{@landed.number}"}
            class="q-link"
          >{gettext("Open it")}</.link>
        </p>
      </div>
      <div id={"#{@id}-panel"} class="q-onb-paste">
        <%= cond do %>
          <% @current < 2 or (@current == 2 and !@asks) -> %>
            <span class="q-onb-lbl">{gettext("Two ways to connect a machine")}</span>
            <div class="grid gap-3 text-[13px]/5">
              <div class="flex gap-3">
                <.icon name="hero-command-line" class="mt-0.5 size-4.5 flex-none text-muted" />
                <p>
                  <span class="font-medium">{gettext("Connect with a command.")}</span>
                  {gettext(
                    "For a laptop or a server you can open a terminal on: you run one command there, and the key's secret never leaves the machine."
                  )}
                </p>
              </div>
              <div class="flex gap-3">
                <.icon name="hero-key" class="mt-0.5 size-4.5 flex-none text-muted" />
                <p>
                  <span class="font-medium">{gettext("Generate a key in the browser.")}</span>
                  {pgettext(
                    "plain",
                    "For a CI job, a pool, or a machine you can't type on: this page shows the key's secret once, and you copy it into that system."
                  )}
                </p>
              </div>
              <%!-- Said only to one who may add a node and connect it. --%>
              <p :if={@may_add} id={"#{@id}-choose"} class="text-muted">
                {gettext("You choose one for each machine or pool, once you have added it.")}
              </p>
            </div>
            <.listening>{gettext("Listening for the first post from a machine.")}</.listening>
          <% @asks and @command == nil -> %>
            <span id={"#{@id}-ask"} class="q-onb-lbl">
              {gettext("How do you want to connect %{node}?", node: @target.name)}
            </span>
            <div id={"#{@id}-ways"} class="grid text-[13px]/5">
              <div
                :for={{way, index} <- Enum.with_index(@ways)}
                id={"#{@id}-way-#{way}"}
                class={["flex items-start gap-3 py-3", index > 0 && "border-t border-line"]}
              >
                <.icon name={way_icon(way)} class="mt-0.5 size-4.5 flex-none text-muted" />
                <div class="grid min-w-0 flex-1 gap-1">
                  <p class="font-medium">{way_title(way)}</p>
                  <p class="text-muted">{way_for(way)}</p>
                </div>
                <.button
                  :if={way == :enrol}
                  id={"#{@id}-enrol"}
                  variant={if index == 0, do: "primary", else: "default"}
                  phx-click="get_command"
                  aria-label={way_label(way, @target.name)}
                  class="flex-none"
                >
                  {way_words(way)}
                </.button>
                <.button
                  :if={way == :generate}
                  id={"#{@id}-generate"}
                  variant={if index == 0, do: "primary", else: "default"}
                  navigate={generate_path(@scope, @target)}
                  aria-label={way_label(way, @target.name)}
                  class="flex-none"
                >
                  {way_words(way)}
                </.button>
              </div>
            </div>
            <.listening>{gettext("Listening for the first post from a machine.")}</.listening>
          <% @asks -> %>
            <span class="q-onb-lbl">
              {gettext("What you run on %{node}", node: @target.name)}
            </span>
            <ApiaryWeb.NodeComponents.unreachable_server
              id={"#{@id}-unreachable"}
              url={@server}
              instance_admin={Apiary.Access.instance_admin?(@scope)}
            />
            <%!-- The gateway the command goes through, if any: a node on Default gateway
                 while none is the default reads nothing here. --%>
            <ApiaryWeb.NodeComponents.through_gateway
              :if={@through}
              id={"#{@id}-gateway"}
              node={@target}
              gateway={@through}
              connected={@through_connected}
            />
            <.code_block
              id={"#{@id}-command"}
              code={
                ApiaryWeb.NodeComponents.enrol_command(@server, @command.code.(),
                  via: @through && @through.url
                )
              }
              copy_label={gettext("Copy command")}
              wrap
            />
            <ApiaryWeb.NodeComponents.via_ca_line id={"#{@id}-via-ca"} gateway={@through} />
            <p id={"#{@id}-works"} class="text-[13px]/5 text-muted">
              {gettext("It works once, until %{time}. This is the only time it is shown.",
                time: Format.time(@command.expires_at)
              )}
            </p>
            <.listening id={"#{@id}-waiting"}>
              {gettext("Waiting for %{node} to run it.", node: @target.name)}
            </.listening>
          <% !@landed -> %>
            <.listening>
              <span :if={!@used}>{gettext("Listening for the first post from a machine.")}</span>
              <span :if={@used}>
                <.rich text={
                  rich_gettext("Listening for the first run. %{key} verified %{when}.",
                    key: {:m, @used.label, "font-mono text-[12.5px]"},
                    when: relative_time(%{__changed__: nil, at: @used.last_used_at})
                  )
                } />
              </span>
            </.listening>
          <% true -> %>
        <% end %>
      </div>
    </section>
    <p :if={!@box and !@landed} class="q-onb-after">
      {gettext("No runs yet")}
    </p>
    """
  end

  defp instance_node?(node), do: is_nil(node.organisation_id) and is_nil(node.workspace_id)

  @doc false
  # passed_line/1 is the line of a test run that passed, `run` its registered run, which
  # the set-up's Test run step shows (`ApiaryWeb.WorkspaceSetupLive`).
  def passed_line(%{node: %{name: name} = pool}) do
    if instance_node?(pool),
      do: gettext("Test run passed: the agent answered on a machine of the Qory Pool."),
      else: gettext("Test run passed: the agent answered on a machine of %{pool}.", pool: name)
  end

  # A run has no node when its key named none, or when its node was purged.
  def passed_line(_run), do: gettext("Test run passed: the agent answered on a machine.")

  @doc false
  # test_failed/1 is the line of a test run that failed for `cause`
  # (`Apiary.WorkspaceSetup.test_run/2`), which the set-up's Test run step shows. A run
  # that stopped while its machine was prepared shows the step and the cause line of the
  # **Run** list in the run's Timeline (`Apiary.Runs.Preparation`), with a link to the
  # run's Timeline; any other run its end as the run page shows it. `path` is the run
  # page's path.
  attr :cause, :atom, required: true
  attr :dispatch_run, :any, default: nil
  attr :run, :any, default: nil
  attr :preparation, :map, default: nil

  attr :choice, :any,
    default: nil,
    doc: "the model choice a new test run takes, as `{level, choice}`"

  attr :path, :string, default: nil
  attr :item, :integer, default: nil, doc: "the number of the test run's work item"

  attr :pool, :any,
    default: nil,
    doc: "the ready pool, else the first pool that serves the workspace's runs, or nil"

  attr :machine, :string, default: nil, doc: "the name of the machine a lost run ran on"
  attr :workspace, :string, default: nil, doc: "the workspace's name"

  def test_failed(%{cause: cause, preparation: %{stopped: %{} = stopped}} = assigns)
      when cause in [:ended, :silent] do
    assigns =
      assign(assigns,
        step: Preparation.stopped_step(assigns.preparation),
        what: ApiaryWeb.PreparationComponents.cause_what(stopped),
        fix: stopped.fix && ApiaryWeb.Support.stored_line(stopped.fix)
      )

    ~H"""
    <.rich text={rich_gettext("The test run stopped at %{step}.", step: {:part, :step})}>
      <:part name={:step}><.external_text text={@step} /></:part>
    </.rich>
    <.rich text={@what} /> <.rich :if={@fix} text={@fix} />
    <.link id="set-up-test-preparation" navigate={@path <> "#prepare-machine"} class="q-link">
      {gettext("Open the run's steps")}
    </.link>
    """
  end

  def test_failed(%{cause: :ended} = assigns) do
    assigns = assign(assigns, :line, ended_line(assigns.run, assigns.preparation))

    ~H"""
    {@line}
    <.link navigate={@path} class="q-link">{gettext("See the run")}</.link>
    """
  end

  # A test run with no run record: why, by its run of the queue's end cause, where the
  # set-up has a fix for that cause.
  def test_failed(%{cause: :no_run, dispatch_run: %{end_cause: cause}} = assigns) do
    assigns = assign(assigns, :words, no_run_words(cause, assigns.choice))

    ~H"""
    {gettext("The test run ended before a machine started it.")}
    <.rich text={@words} />
    """
  end

  def test_failed(assigns) do
    assigns = assign(assigns, :line, failed_line(assigns.cause, assigns))
    ~H|<.rich text={@line} />|
  end

  # What fixes a test run that ended at its claim, and why it ended
  # (`Apiary.Dispatches.Handover`, `Apiary.Dispatches.RunSettings`). A cause of the model
  # choice has words only while the choice in effect is the Model step's, the workspace's
  # (level 5) and not locked. The other causes of the claim have no fix on the set-up's
  # steps.
  defp no_run_words(:inputs_invalid, _choice),
    do:
      gettext(
        "Shorten the line in Say hi to your agent, then press Run the test. The line breaks a rule for the agent's input, such as its size limit."
      )

  defp no_run_words(cause, {5, %{locked: false}})
       when cause in [:runtime_unserved, :key_gone, :provider_gone],
       do: model_step_words(cause)

  # A run of a stage whose workflows share one run, whose model choices did not fit the
  # one run at its claim: its line without the values, whatever the choice in effect.
  defp no_run_words(:model_choice_missing, _choice),
    do:
      gettext(
        "Run the round again. A workflow of the stage had no model, and that workflow's runtime could not use the provider that the run would start on."
      )

  defp no_run_words(:session_key_missing, _choice),
    do:
      gettext(
        "Run the round again. A workflow of the stage would run on a provider that has no key in the run, or on a second API of a provider that an earlier workflow uses."
      )

  defp no_run_words(:too_many_providers, _choice),
    do:
      gettext(
        "Run the round again. The workflows of the stage used more than 6 model providers, and one run takes keys of at most 6."
      )

  defp no_run_words(_cause, _choice),
    do: gettext("No run was recorded, so this step cannot show why.")

  defp model_step_words(:runtime_unserved),
    do:
      gettext(
        "Choose the model again on the Model step, then press Run the test. The chosen runtime is no longer in Qory Apiary's catalogue, or the chosen model provider no longer serves it."
      )

  defp model_step_words(:key_gone),
    do:
      gettext(
        "Choose another provider on the Model step, or add a key to that provider in Organisation settings › Model provider keys, then press Run the test. The model provider chosen for this workspace has no key."
      )

  defp model_step_words(:provider_gone),
    do:
      gettext(
        "The chosen model provider fails its checks. Choose or add another provider on the Model step, then press Run the test."
      )

  # A pool or a machine with an organisation is one the workspace's owners and admins can
  # check on the Machines page; the instance's pool, with none, only support can.
  defp failed_line(:no_machine, %{pool: %{organisation_id: id} = pool}) when not is_nil(id),
    do:
      gettext(
        "Check on the Machines page that a machine of %{pool} is running. No machine has taken the test run yet.",
        pool: ApiaryWeb.NodeComponents.shown_name(pool)
      )

  defp failed_line(:no_machine, %{item: item}),
    do:
      rich_gettext(
        "%{contact_support} with work item #%{number}. No machine has taken the test run yet.",
        contact_support: ApiaryWeb.Support.rich(),
        number: item
      )

  defp failed_line(:model_key_missing, _assigns),
    do: gettext("Add a model key on the Model step. The gateway had no model key for the run.")

  defp failed_line(:silent, %{run: %{node: %{organisation_id: id}}, machine: machine})
       when not is_nil(id) and is_binary(machine),
       do:
         gettext(
           "Check on the Machines page that %{machine} is running, then press Run the test. The machine stopped responding during the test run.",
           machine: machine
         )

  defp failed_line(:silent, %{workspace: workspace}) when is_binary(workspace),
    do:
      gettext(
        "The test run was lost, because its machine stopped responding. Nothing in %{workspace} needs to change. Press Run the test again.",
        workspace: workspace
      )

  defp failed_line(:silent, _assigns),
    do:
      gettext(
        "The test run was lost, because its machine stopped responding. Press Run the test again."
      )

  # How a test run's run ended, as the run page's header shows its state and reason
  # (`ApiaryWeb.RunComponents.exit_note/1`), after the session started where it did. A
  # refusal whose code the run page has words for (`refusal_cause/1`) has a line of its
  # own; any other refusal with a code has no words, so its line has no reason.
  defp ended_line(run, preparation) do
    code = shown_refusal_code(run)

    case code && refusal_cause(code) do
      :settings_check ->
        gettext(
          "The test run failed: the run's settings did not pass a check on the machine (%{code}).",
          code: code
        )

      :engine_unreachable ->
        gettext(
          "The test run failed: the machine could not check an earlier run's container (%{code}).",
          code: code
        )

      _none ->
        if run.state == "lost" and run.reason == "session_lost" do
          gettext("The test run was lost, because its machine stopped responding.")
        else
          session? = match?(%{session_started_at: %DateTime{}}, preparation)
          reason = if is_nil(code), do: exit_note(run)
          ended_line(run.state, session?, reason)
        end
    end
  end

  defp ended_line("failed", true, nil),
    do: gettext("The test run failed after the session started.")

  defp ended_line("failed", true, reason),
    do: gettext("The test run failed after the session started: %{reason}.", reason: reason)

  defp ended_line("failed", false, nil), do: gettext("The test run failed.")

  defp ended_line("failed", false, reason),
    do: gettext("The test run failed: %{reason}.", reason: reason)

  defp ended_line("lost", true, nil),
    do: gettext("The test run was lost after the session started.")

  defp ended_line("lost", true, reason),
    do: gettext("The test run was lost after the session started: %{reason}.", reason: reason)

  defp ended_line("lost", false, nil), do: gettext("The test run was lost.")

  defp ended_line("lost", false, reason),
    do: gettext("The test run was lost: %{reason}.", reason: reason)

  defp ended_line("cancelled", true, nil),
    do: gettext("The test run was cancelled after the session started.")

  defp ended_line("cancelled", true, reason),
    do:
      gettext("The test run was cancelled after the session started: %{reason}.",
        reason: reason
      )

  defp ended_line("cancelled", false, nil), do: gettext("The test run was cancelled.")

  defp ended_line("cancelled", false, reason),
    do: gettext("The test run was cancelled: %{reason}.", reason: reason)

  # A run of another state whose test run ended: completed, but not by its exit.
  defp ended_line(_state, _session, _reason), do: gettext("The test run ended without passing.")

  # The two ways to connect a node or pool, its kind's way first: a machine runs a
  # command, a pool's shared key is generated in the browser.
  defp key_ways(%{kind: :pool}), do: [:generate, :enrol]
  defp key_ways(_target), do: [:enrol, :generate]

  defp target_path(_scope, nil), do: nil

  defp target_path(scope, target),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/machines/#{target}/access-key"

  defp generate_path(scope, target),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/machines/#{target}/access-key/generate"

  defp way_icon(:enrol), do: "hero-command-line"
  defp way_icon(:generate), do: "hero-key"

  defp way_title(:enrol), do: gettext("Connect with a command")
  defp way_title(:generate), do: gettext("Generate a key in the browser")

  defp way_for(:enrol), do: gettext("For a laptop or a server you can open a terminal on.")

  defp way_for(:generate),
    do: gettext("For a CI job, a pool of short-lived machines, or a machine you can't type on.")

  defp way_words(:enrol), do: gettext("Get the command")
  defp way_words(:generate), do: gettext("Generate a key")

  defp way_label(:enrol, node), do: gettext("Get the command for %{node}", node: node)
  defp way_label(:generate, node), do: gettext("Generate a key for %{node}", node: node)
end

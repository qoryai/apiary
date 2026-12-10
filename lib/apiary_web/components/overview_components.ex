defmodule ApiaryWeb.OverviewComponents do
  @moduledoc """
  The components of the workspace overview, each a level with a distinct look (`docs/ui.md`,
  Lists): the summary (the largest numbers on the page), then blocks, each one box with a
  band and rows or lines and nothing boxed inside it: To review, the fourteen-day
  chart, the active targets and Guard; and the empty workspace's one box.

  Every number here is a count the workspace already keeps: `runs` columns the projector
  folded, `access_keys` timestamps, `retention_runs` rows, the policy's mode and version.
  Nothing is inferred. Every component that renders inside a list takes its `id` from the
  caller, so a live update patches a row in place and never by index. Times tick in the
  browser under the `Ticker` hook, as everywhere.

  The policy's parts are the `security` feature's: the policy lines of `guard/1`, the
  attention items of kinds `:denied` (an allow is a rule), `:behind` and `:enforce`. None
  of them asks for itself; the caller leaves them out where the feature is off, and what
  remains names, links to and offers nothing of the policy.
  """
  use Phoenix.Component
  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.RichText

  import ApiaryWeb.CoreComponents,
    only: [
      button: 1,
      code_block: 1,
      icon: 1,
      listening: 1,
      sparkline: 1,
      steps: 1
    ]

  import ApiaryWeb.ExternalText, only: [external_text: 1]

  import ApiaryWeb.RunComponents,
    only: [
      beat: 1,
      exit_note: 1,
      format_seconds: 1,
      given_title: 1,
      heard_at: 1,
      refusal_cause: 1,
      relative_time: 1,
      rule_panel: 1,
      shown_refusal_code: 1,
      shown_target_label: 3,
      state_label: 2,
      target_name: 1,
      tool_mark: 1
    ]

  alias Apiary.Runs.Preparation
  alias ApiaryWeb.Format
  alias Phoenix.LiveView.JS

  # The run API's rule, which a head of `shown_host/1` matches on. A function head cannot
  # call `Apiary.Runs.RunApi.rule/0`, so the rule is set here at compile time.
  @run_api_rule Apiary.Runs.RunApi.rule()

  ## The summary

  @doc """
  The summary: four numbers, the largest type on the page, each a link to the list it
  counts: alive now, runs, runs that ended badly and denied attempts over the chart's
  days. `facts` is nil while the activity read is in flight; `quiet` is how many alive
  runs have gone quiet; `destinations` the count of denied destinations when it could be
  made, else nil.
  """
  attr :id, :string, default: "overview-strip"
  attr :alive, :integer, required: true
  attr :quiet, :integer, default: 0
  attr :facts, :any, required: true, doc: "nil while loading, else the 14-day totals"

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :destinations, :any, default: nil
  attr :days, :integer, default: 14

  attr :from, Date,
    default: nil,
    doc: "the first of the days counted, so a number leads to the list of what it counts"

  def summary(assigns) do
    assigns =
      assign(assigns,
        range:
          if(assigns.from,
            do: %{"from" => Date.to_iso8601(assigns.from)},
            else: %{"since" => "14d"}
          )
      )

    ~H"""
    <section
      id={@id}
      class="q-sum"
      aria-label={gettext("Summary")}
      aria-busy={to_string(is_nil(@facts))}
    >
      <div class="q-sum-in">
        <.link
          id={"#{@id}-alive"}
          navigate={
            ~p"/#{@scope.organisation}/#{@scope.workspace}/runs?#{%{"state" => "pending,running,cancelling"}}"
          }
          class="q-sum-c"
          aria-label={
            ngettext(
              "%{number} run alive now: open them",
              "%{number} runs alive now: open them",
              @alive,
              number: Format.number(@alive)
            )
          }
        >
          <span class="q-sum-k">{gettext("Alive now")}</span>
          <span class="q-sum-v">{Format.number(@alive)}</span>
          <span class="q-sum-s">{alive_sub(@alive, @quiet)}</span>
        </.link>
        <.summary_cell
          id={"#{@id}-runs"}
          label={
            ngettext("Runs, %{number} day", "Runs, %{number} days", @days,
              number: Format.number(@days)
            )
          }
          navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/runs?#{@range}"}
          value={@facts && @facts.runs}
          sub={@facts && runs_sub(@facts)}
        />
        <.summary_cell
          id={"#{@id}-bad"}
          label={
            ngettext("Ended badly, %{number} day", "Ended badly, %{number} days", @days,
              number: Format.number(@days)
            )
          }
          navigate={
            ~p"/#{@scope.organisation}/#{@scope.workspace}/runs?#{Map.put(@range, "state", Enum.join(Apiary.Runs.Run.ended_badly_states(), ","))}"
          }
          value={@facts && @facts.ended_badly}
          sub={@facts && bad_sub(@facts)}
        />
        <.summary_cell
          id={"#{@id}-denied"}
          label={
            ngettext("Denied attempts, %{number} day", "Denied attempts, %{number} days", @days,
              number: Format.number(@days)
            )
          }
          navigate={
            ~p"/#{@scope.organisation}/#{@scope.workspace}/network?#{%{"decision" => "denied"}}"
          }
          short={
            ngettext("Denied, %{number} day", "Denied, %{number} days", @days,
              number: Format.number(@days)
            )
          }
          value={@facts && @facts.denied}
          sub={@facts && denied_sub(@facts, @destinations)}
        />
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :short, :string, default: nil, doc: "the label where the strip is narrow"
  attr :navigate, :string, required: true
  attr :value, :any, required: true
  attr :sub, :any, required: true

  defp summary_cell(assigns) do
    ~H"""
    <.link :if={@value} id={@id} navigate={@navigate} class="q-sum-c">
      <span class={["q-sum-k", @short && "q-sum-long"]}>{@label}</span>
      <span :if={@short} class="q-sum-k q-sum-short">{@short}</span>
      <span class="q-sum-v">{Format.number(@value)}</span>
      <span class="q-sum-s">{@sub}</span>
    </.link>
    <div :if={is_nil(@value)} class="q-sum-c" aria-hidden="true">
      <span class="q-sum-k">{@short || @label}</span>
      <span class="skeleton q-skel-v"></span>
      <span class="skeleton q-skel-line w-3/4"></span>
    </div>
    """
  end

  defp alive_sub(0, _quiet), do: gettext("none")

  defp alive_sub(_alive, quiet) when quiet > 0,
    do:
      ngettext("%{number} gone quiet", "%{number} gone quiet", quiet,
        number: Format.number(quiet)
      )

  defp alive_sub(_alive, _quiet), do: gettext("starting or running")

  defp runs_sub(%{runs: 0}), do: gettext("none")

  defp runs_sub(facts),
    do: gettext("%{number} ended well", number: Format.number(facts.ended_well))

  defp bad_sub(%{runs: 0}), do: gettext("none")

  defp bad_sub(facts),
    do:
      gettext("%{percent}% of the runs",
        percent: Format.number(round(facts.ended_badly / facts.runs * 100))
      )

  defp denied_sub(%{denied: 0}, _destinations), do: gettext("none")

  defp denied_sub(_facts, destinations) when is_integer(destinations) and destinations > 0 do
    ngettext("to %{number} destination", "to %{number} destinations", destinations,
      number: Format.number(destinations)
    )
  end

  defp denied_sub(_facts, _destinations), do: ""

  @doc "A sum of dollars: two decimals, four when the sum is under a cent."
  def cost_text(%Decimal{} = cost) do
    if Decimal.compare(cost, Decimal.new("0.01")) == :lt and Decimal.compare(cost, 0) == :gt,
      do: "$" <> Format.number(cost, digits: 4),
      else: "$" <> Format.number(cost, digits: 2)
  end

  def cost_text(_cost), do: gettext("n/a")

  ## To review

  @doc """
  The list of acts: one line an item, its mark, its subject (the only strong text), where
  it is, the reason in a few words, when, and the one act that settles it. `items` is
  ordered and bounded by the caller; an empty list renders nothing at all: when there is
  nothing to do the block is absent. `shared` is the target paths on more than one
  system, whose system is shown. A denied destination's Allow opens its panel
  (`RunComponents.rule_panel/1`, the page's `panel`) inside the item, under its subject.
  """
  attr :id, :string, required: true
  attr :items, :list, required: true
  attr :count, :integer, required: true, doc: "the items not yet resolved, shown and beyond"
  attr :more, :map, default: nil, doc: "%{count:, navigate:, title:}, and `label:`, what it says"
  attr :shared, :any, default: MapSet.new()

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :can_set_mode?, :boolean, default: false
  attr :now, :any, required: true

  attr :panel, :map,
    default: nil,
    doc: "the page's open panel of an item's Allow (`RunComponents.rule_panel/1`), by `item_id`"

  def attention(assigns) do
    ~H"""
    <section :if={@items != []} id={@id} class="q-blk q-att" aria-labelledby={"#{@id}-h"}>
      <div class="q-band">
        <h2 id={"#{@id}-h"}>{gettext("To review")}</h2>
        <span id={"#{@id}-n"} class="q-band-n">{Format.number(@count)}</span>
      </div>
      <ul
        id={"#{@id}-list"}
        class="q-rows"
        aria-label={
          ngettext("%{number} item to review", "%{number} items to review", @count,
            number: Format.number(@count)
          )
        }
      >
        <.attention_item
          :for={item <- @items}
          scope={@scope}
          item={item}
          shared={@shared}
          can_set_mode?={@can_set_mode?}
          now={@now}
          panel={@panel && @panel.item_id == item.id && @panel}
        />
      </ul>
      <.link
        :if={@more}
        id={"#{@id}-more"}
        navigate={@more.navigate}
        class="q-more"
        title={@more.title}
      >
        {@more[:label] ||
          ngettext("and %{number} more", "and %{number} more", @more.count,
            number: Format.number(@more.count)
          )}
        <.icon name="hero-arrow-right-micro" class="size-3.5" />
      </.link>
    </section>
    """
  end

  attr :scope, :map, required: true
  attr :item, :map, required: true
  attr :shared, :any, required: true
  attr :can_set_mode?, :boolean, required: true
  attr :now, :any, required: true
  attr :panel, :any, default: nil

  defp attention_item(assigns) do
    ~H"""
    <li
      id={@item.id}
      class={["q-ar", @item.resolved && "q-resolved", @item.arrived && "q-arrived"]}
      data-kind={@item.kind}
    >
      <.attention_mark item={@item} />
      <span class="q-ar-subj"><.attention_subject scope={@scope} item={@item} /></span>
      <span class="q-ar-where"><.attention_where item={@item} shared={@shared} /></span>
      <span class="q-ar-why" title={reason_title(@item, @can_set_mode?)}>
        <%= if @item.resolved && @item.resolved[:what] do %>
          {@item.resolved.what}
        <% else %>
          <.attention_reason item={@item} now={@now} />
        <% end %>
      </span>
      <span class="q-ar-when"><.attention_when item={@item} /></span>
      <span class="q-ar-act">
        <%= if @item.resolved do %>
          <span :if={@item.resolved[:done]} class="q-done" id={"#{@item.id}-done"} tabindex="-1">
            <.icon name="hero-check-micro" class="size-3" />{@item.resolved.done}
          </span>
        <% else %>
          <.attention_act
            scope={@scope}
            item={@item}
            shared={@shared}
            can_set_mode?={@can_set_mode?}
          />
        <% end %>
      </span>
      <div :if={@panel && !@item.resolved} id={"#{@item.id}-panel"} class="q-ar-panel">
        <.rule_panel panel={@panel} />
      </div>
    </li>
    """
  end

  attr :item, :map, required: true

  defp attention_mark(%{item: %{resolved: %{mark: mark}}} = assigns) when not is_nil(mark) do
    ~H"""
    <span :if={@item.resolved.mark == :allowed} class="q-amk q-mark-ok" title={gettext("Allowed")}>
      <.icon name="hero-check-micro" class="size-3.5" /><span class="sr-only">{gettext("Allowed")}</span>
    </span>
    <span
      :if={@item.resolved.mark == :resolved}
      class="q-amk q-mark-faint"
      title={gettext("Resolved")}
    >
      <.icon name="hero-check-micro" class="size-3.5" /><span class="sr-only">{gettext("Resolved")}</span>
    </span>
    """
  end

  defp attention_mark(assigns) do
    assigns = assign(assigns, mark: mark(assigns.item))

    ~H"""
    <span class={["q-amk", "q-amk-#{@mark.tone}"]} title={@mark.word}>
      <.icon :if={@mark.icon} name={@mark.icon} class="size-3.5" />
      <span class="sr-only">{@mark.word}</span>
    </span>
    """
  end

  # The one mark of a row, the only colour on it: red for a denial, amber for a run that
  # needs a look, grey for the policy and a key.
  defp mark(%{kind: :denied, locked: locked}) when is_binary(locked),
    do: %{tone: "plain", icon: "hero-lock-closed-micro", word: gettext("Locked")}

  defp mark(%{kind: :denied, above: above, level: %{name: name}}) when is_binary(above),
    do: %{
      tone: "plain",
      icon: "hero-lock-closed-micro",
      word: gettext("Decided by %{name}'s policy", name: name)
    }

  defp mark(%{kind: :denied}),
    do: %{tone: "denied", icon: "hero-no-symbol-micro", word: gettext("Not allowed")}

  defp mark(%{kind: :quiet}), do: %{tone: "quiet", icon: nil, word: gettext("Quiet")}
  defp mark(%{kind: :lost}), do: %{tone: "lost", icon: nil, word: gettext("Lost")}

  defp mark(%{kind: :behind}),
    do: %{
      tone: "warn",
      icon: "hero-exclamation-triangle-micro",
      word: gettext("Behind the policy in force")
    }

  defp mark(%{kind: :enforce}),
    do: %{tone: "plain", icon: "hero-shield-exclamation-micro", word: gettext("Policy")}

  defp mark(%{kind: :idle_key}),
    do: %{tone: "faint", icon: "hero-key-micro", word: gettext("Access key")}

  attr :scope, :map, required: true
  attr :item, :map, required: true

  # A denied destination, its texts as a page shows Forager's (`shown_destination/1`).
  # One of a tool's host is a denied request to that tool: it leads with the tool, then
  # the path, then the host, as the list of what enforce would start denying names it
  # (`Apiary.Policy.denied_destinations/2`).
  defp attention_subject(%{item: %{kind: :denied} = item} = assigns) do
    assigns = assign(assigns, :d, shown_destination(item))

    if is_binary(item[:tool]),
      do: denied_tool_subject(assigns),
      else: denied_subject(assigns)
  end

  defp attention_subject(%{item: %{kind: kind}} = assigns)
       when kind in [:quiet, :lost, :behind] do
    ~H"""
    <.link
      navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/runs/#{@item.run.number}"}
      class="q-ar-t"
      title={row_title(@item.run)}
    >
      <.external_text text={shown_title(@item.run)} />
      {if !shown_title(@item.run), do: row_title(@item.run)}
    </.link>
    <span class="q-ar-id">{gettext("Run %{run}", run: @item.run.number)}</span>
    """
  end

  defp attention_subject(%{item: %{kind: :enforce}} = assigns) do
    ~H"""
    <span class="q-ar-t">
      <.rich text={
        rich_gettext("%{observe} is the workspace's default",
          observe: {:term, gettext("Observe"), mode_tip()}
        )
      } />
    </span>
    """
  end

  defp attention_subject(%{item: %{kind: :idle_key}} = assigns) do
    ~H"""
    <span class="q-ar-t q-mono" title={@item.key.label}>{@item.key.label}</span>
    <span class="q-ar-id">{@item.key.key_id}</span>
    """
  end

  defp denied_tool_subject(assigns) do
    ~H"""
    <span
      class="q-host q-dest-tool q-ar-t q-mono"
      title={destination_title(@d)}
    >
      <.tool_mark name={@d.tool} /><span
        :if={@item.path not in [nil, ""]}
        class="q-path"
      >{@d.path}</span><span class="q-port"><bdi>{@d.host}</bdi>{port_words(@d)}</span>
    </span>
    """
  end

  defp denied_subject(assigns) do
    ~H"""
    <span class="q-host q-ar-t q-mono" title={destination_title(@d)}>
      <bdi>{@d.host}</bdi><span :if={@d.port} class="q-port">:{@d.port}</span><span
        :if={@item.held && @item.path not in [nil, ""]}
        class="q-path"
      >{@d.path}</span>
    </span>
    """
  end

  # A denied destination's host, path and tool, texts Forager sent, as an external
  # system's text is shown (`shown/1`), or marked (`Apiary.ExternalText.marked/1`) where
  # nothing is left of one it sent, since the item's case follows what was sent. A host
  # the wall refused for its form, and a path it refused as one that reads two ways
  # (`wall`), are marked, since what is wrong with them is the reason. A request to the run
  # API shows the instance's host, with no port (`Apiary.Runs.RunApi`).
  defp shown_destination(item) do
    %{
      host: shown_host(item),
      port: if(run_api?(item), do: nil, else: item.port),
      path: shown_path(item),
      tool: shown_sent(item[:tool])
    }
  end

  defp run_api?(%{wall: %{rule: rule}}), do: Apiary.Runs.RunApi.run_api?(rule)
  defp run_api?(_item), do: false

  defp shown_host(%{wall: %{rule: "wall:host-form"}, host: host}),
    do: Apiary.ExternalText.marked(host)

  defp shown_host(%{wall: %{rule: @run_api_rule}}), do: Apiary.Runs.RunApi.host()

  defp shown_host(%{host: host}), do: shown_sent(host)

  defp shown_path(%{path: path}) when path in [nil, ""], do: ""

  defp shown_path(%{wall: %{path_rule: "wall:ambiguous-path"}, path: path}),
    do: Apiary.ExternalText.marked(path)

  defp shown_path(%{path: path}), do: shown_sent(path)

  defp shown_sent(text) when text in [nil, ""], do: nil
  defp shown_sent(text), do: shown(text) || Apiary.ExternalText.marked(text)

  # A denied destination's host in an act's name, where `<bdi>` cannot go, as the
  # subject shows it (`shown_destination/1`).
  defp label_host(item), do: shown_host(item)

  attr :item, :map, required: true
  attr :shared, :any, required: true

  defp attention_where(%{item: %{kind: :denied, targets: [target]}} = assigns) do
    assigns = assign(assigns, :target, target)

    ~H"""
    <.target_name system={@target.system} path={@target.path} shared={@shared} />
    """
  end

  defp attention_where(%{item: %{kind: :denied, targets: []}} = assigns) do
    ~H"""
    <span class="q-faint">{gettext("no target")}</span>
    """
  end

  defp attention_where(%{item: %{kind: :denied, targets: targets}} = assigns) do
    assigns = assign(assigns, :n, length(targets))

    ~H"""
    {ngettext("%{number} target", "%{number} targets", @n, number: Format.number(@n))}
    """
  end

  # The run's target path is a text Forager sent: one with nothing left to show is marked
  # (`ApiaryWeb.RunComponents.target_name/1`), since it was sent; a run that sent none has
  # no target.
  defp attention_where(%{item: %{kind: kind, run: run}} = assigns)
       when kind in [:quiet, :lost, :behind] do
    assigns = assign(assigns, run: run, path: run.target_path not in [nil, ""])

    ~H"""
    <.target_name
      :if={@run.target_system && @path}
      system={@run.target_system}
      path={@run.target_path}
      shared={@shared}
    />
    <span :if={!(@run.target_system && @path)} class="q-faint">
      {gettext("no target")}
    </span>
    """
  end

  defp attention_where(%{item: %{kind: :enforce}} = assigns) do
    ~H"""
    {gettext("Policy")}
    """
  end

  defp attention_where(%{item: %{kind: :idle_key}} = assigns) do
    ~H"""
    {@item.key.node.name}
    """
  end

  attr :item, :map, required: true
  attr :now, :any, required: true

  defp attention_reason(%{item: %{kind: :denied, locked: locked}} = assigns)
       when is_binary(locked) do
    ~H"""
    {gettext("Denied by a locked rule")}
    """
  end

  defp attention_reason(%{item: %{kind: :denied, above: above, level: %{}}} = assigns)
       when is_binary(above) do
    ~H"""
    {gettext("Denied by %{name}'s policy", name: @item.level.name)}
    """
  end

  defp attention_reason(%{item: %{kind: :denied}} = assigns) do
    ~H"""
    {gettext("Denied %{times} in %{runs}", times: times(@item.denied), runs: runs_count(@item.runs))}
    """
  end

  defp attention_reason(%{item: %{kind: :quiet}} = assigns) do
    ~H"""
    <.rich text={
      rich_gettext("No heartbeat for %{since}",
        since: since(%{__changed__: nil, at: heard_at(@item.run)})
      )
    } />
    """
  end

  defp attention_reason(%{item: %{kind: :lost}} = assigns) do
    ~H"""
    {lost_words(@item.run)}
    """
  end

  defp attention_reason(%{item: %{kind: :behind}} = assigns) do
    ~H"""
    <.rich text={
      rich_gettext("On %{reported}; %{in_force} in force",
        reported: version_word(%{__changed__: nil, version: @item.reported}),
        in_force: version_word(%{__changed__: nil, version: @item.in_force})
      )
    } />
    """
  end

  defp attention_reason(%{item: %{kind: :enforce}} = assigns) do
    ~H"""
    <%= cond do %>
      <% @item.uncovered == 0 -> %>
        {gettext("Enforce would deny nothing today")}
      <% is_integer(@item.uncovered) -> %>
        {ngettext(
          "Enforce would deny %{number} destination",
          "Enforce would deny %{number} destinations",
          @item.uncovered,
          number: Format.number(@item.uncovered)
        )}
      <% true -> %>
        {gettext("What enforce would deny is not counted")}
    <% end %>
    """
  end

  defp attention_reason(%{item: %{kind: :idle_key}} = assigns) do
    ~H"""
    <%= if @item.key.last_used_at do %>
      {gettext("Not seen for %{days}", days: days(@item.days))}
    <% else %>
      {gettext("Never used in %{days}", days: days(@item.days))}
    <% end %>
    """
  end

  @doc """
  locked_title/2 is the hover of a destination that `rule`, a locked rule of the
  workspace, denies, for the reader of `scope`: that the rule denies it, then who may
  change it, in the edition's words where it has them
  (`ApiaryWeb.Access.who_may_after/4`). The page reads it with the item, as `locked_who`;
  an item without it says the core's sentence.
  """
  @spec locked_title(Apiary.Accounts.Scope.t(), String.t()) :: String.t()
  def locked_title(scope, rule),
    do:
      ApiaryWeb.Access.who_may_after(
        scope,
        :"security_policy.lock",
        locked_default(rule),
        gettext("A locked workspace rule denies %{rule}.", rule: rule)
      )

  defp locked_default(rule),
    do:
      gettext("A locked workspace rule denies %{rule}. Only an owner can change it.", rule: rule)

  # The longer sentence behind a reason, on hover: what a reader needs to decide.
  defp reason_title(%{resolved: resolved}, _can) when not is_nil(resolved), do: nil

  defp reason_title(%{kind: :denied, locked: locked} = item, _can) when is_binary(locked),
    do: item[:locked_who] || locked_default(locked)

  defp reason_title(%{kind: :denied, above: above, level: %{name: name}}, _can)
       when is_binary(above),
       do:
         gettext("%{name}'s policy denies %{rule}; nothing in this workspace allows it.",
           name: name,
           rule: above
         )

  defp reason_title(%{kind: :denied, elsewhere: %{name: name}}, _can),
    do: gettext("Only %{name}'s policy allows a host here", name: name)

  defp reason_title(%{kind: :quiet, run: run}, _can) do
    interval = beat(run)

    gettext(
      "Heartbeats are due every %{interval}; after %{silence} of silence it is marked lost.",
      interval: format_seconds(interval),
      silence: format_seconds(interval * 3)
    )
  end

  defp reason_title(%{kind: :lost, run: run}, _can), do: lost_tip(run)

  defp reason_title(%{kind: :behind}, _can),
    do: gettext("A run reloads the policy at its next heartbeat.")

  defp reason_title(%{kind: :enforce}, false),
    do: gettext("Only an owner or an admin sets a mode.")

  defp reason_title(%{kind: :enforce}, true), do: mode_tip()

  defp reason_title(%{kind: :idle_key}, _can),
    do: gettext("A key nobody uses is a key to revoke.")

  defp reason_title(_item, _can), do: nil

  attr :item, :map, required: true

  defp attention_when(%{item: %{kind: :denied}} = assigns) do
    ~H"""
    <.relative_time at={@item.last_seen_at} />
    """
  end

  defp attention_when(%{item: %{kind: kind}} = assigns) when kind in [:quiet, :lost, :behind] do
    ~H"""
    <.relative_time at={@item.at || @item.run.started_at || @item.run.inserted_at} />
    """
  end

  defp attention_when(%{item: %{kind: :idle_key, key: key}} = assigns) do
    assigns = assign(assigns, :at, key.last_used_at || key.received_at || key.inserted_at)

    ~H"""
    <span class="tabular-nums">{Format.day(@at)}</span>
    """
  end

  defp attention_when(assigns), do: ~H""

  attr :scope, :map, required: true
  attr :item, :map, required: true
  attr :shared, :any, default: MapSet.new()
  attr :can_set_mode?, :boolean, required: true

  # A denied destination no rule can change, the wall's refusal or a host no rule can name,
  # offers no act: a lock where Allow would be, with the hint of its row's lock on Network
  # access (`RunComponents.wall_tip/1`, `RunComponents.unnameable_tip/0`).
  defp attention_act(%{item: %{kind: :denied, unchangeable: true} = item} = assigns) do
    tip =
      case Map.get(item, :wall) do
        nil -> ApiaryWeb.RunComponents.unnameable_tip()
        wall -> ApiaryWeb.RunComponents.wall_tip(wall)
      end

    assigns = assign(assigns, :tip, tip)

    ~H"""
    <span :if={@tip} id={"#{@item.id}-act"} class="q-act-lock" title={@tip}>
      <.icon name="hero-lock-closed-micro" class="size-3.5" /><span class="sr-only">{@tip}</span>
    </span>
    """
  end

  # A host that every run is allowed today, such as a runtime's: no rule changes it, so it
  # has the lock with the hint of its row's lock on Network access. The hint opens above
  # the lock, flush with its right edge (`q-tip-end`), so the card's edge does not cut it.
  defp attention_act(%{item: %{kind: :denied, required: true}} = assigns) do
    ~H"""
    <ApiaryWeb.RunComponents.act_lock
      id={"#{@item.id}-act"}
      tip={gettext("Allowed for every run")}
      placement="tooltip-top q-tip-end"
    />
    """
  end

  defp attention_act(%{item: %{kind: :denied, locked: locked}} = assigns)
       when is_binary(locked) do
    ~H"""
    <.link
      id={"#{@item.id}-rule"}
      navigate={ApiaryWeb.ConnectionLive.Rules.rule_path(@scope, nil, @item.locked)}
      class="q-act"
    >
      {gettext("Open the rule")}
    </.link>
    """
  end

  # A destination the level above decides, by a deny of its own or because it allows only
  # its own hosts: no allow written here would be in force. The way to its page for one who
  # may change it there, and a lock with the reason for the rest, as Network access does.
  defp attention_act(%{item: %{kind: :denied, above: above, level: %{} = level}} = assigns)
       when is_binary(above) do
    assigns =
      assign(assigns,
        link: level.link,
        tip: gettext("Decided by %{name}'s policy", name: level.name)
      )

    ~H"""
    <.link
      :if={@link}
      id={"#{@item.id}-rule"}
      navigate={@link.path <> "?" <> URI.encode_query(%{"rule" => @item.above})}
      class="q-act"
    >
      {gettext("Open the rule")}
    </.link>
    <span :if={!@link} id={"#{@item.id}-act"} class="q-act-lock" title={@tip}>
      <.icon name="hero-lock-closed-micro" class="size-3.5" /><span class="sr-only">{@tip}</span>
    </span>
    """
  end

  defp attention_act(%{item: %{kind: :denied, elsewhere: %{} = level}} = assigns) do
    # The level's New rule page with the host, for one who may change it there and where
    # the edition gives one (`c:ApiaryWeb.Edition.above_policy_link/1`).
    new_rule_path =
      case level.link do
        %{can_change: true, new_rule_path: path} when is_binary(path) -> path
        _ -> nil
      end

    assigns =
      assign(assigns,
        level: level,
        new_rule_path: new_rule_path,
        host: label_host(assigns.item),
        tip: gettext("Only %{name}'s policy allows a host here", name: level.name)
      )

    ~H"""
    <.link
      :if={@new_rule_path}
      id={"#{@item.id}-act"}
      navigate={
        @new_rule_path <>
          "?" <>
          URI.encode_query(%{
            "host" => @item.host,
            "back" => ~p"/#{@scope.organisation}/#{@scope.workspace}"
          })
      }
      class="q-act"
      title={@tip}
      aria-label={gettext("Allow %{host} in %{name}'s policy", host: @host, name: @level.name)}
    >
      {gettext("Allow in %{name}'s policy", name: @level.name)}
    </.link>
    <span
      :if={!@new_rule_path}
      id={"#{@item.id}-act"}
      class="q-act-lock"
      title={@tip}
    >
      <.icon name="hero-lock-closed-micro" class="size-3.5" /><span class="sr-only">{@tip}</span>
    </span>
    """
  end

  defp attention_act(%{item: %{kind: :denied, targets: [target]}} = assigns) do
    assigns = assign(assigns, :target, target)

    ~H"""
    <button
      id={"#{@item.id}-act"}
      type="button"
      class="q-act"
      aria-label={
        gettext("Allow %{host} for %{target}",
          host: label_host(@item),
          target: shown_target_label(@target.system, @target.path, @shared)
        )
      }
      aria-expanded={to_string(@item[:expanded] == true)}
      aria-controls={"#{@item.id}-panel"}
      phx-click={JS.push("rule_open", value: %{id: @item.id, level: "target"})}
    >
      {gettext("Allow here")}
    </button>
    """
  end

  defp attention_act(%{item: %{kind: :denied, targets: []}} = assigns) do
    ~H"""
    <button
      id={"#{@item.id}-act"}
      type="button"
      class="q-act"
      aria-label={gettext("Allow %{host} for the workspace", host: label_host(@item))}
      aria-expanded={to_string(@item[:expanded] == true)}
      aria-controls={"#{@item.id}-panel"}
      phx-click={JS.push("rule_open", value: %{id: @item.id, level: "workspace"})}
    >
      {gettext("Allow")}
    </button>
    """
  end

  defp attention_act(%{item: %{kind: :denied}} = assigns) do
    ~H"""
    <button
      id={"#{@item.id}-act"}
      type="button"
      class="q-act"
      aria-label={gettext("Allow %{host}, choose a scope", host: label_host(@item))}
      aria-expanded={to_string(@item[:expanded] == true)}
      aria-controls={"#{@item.id}-panel"}
      phx-click={JS.push("rule_open", value: %{id: @item.id, level: "choose"})}
    >
      {gettext("Allow")}
    </button>
    """
  end

  defp attention_act(%{item: %{kind: :lost}} = assigns) do
    ~H"""
    <.link
      id={"#{@item.id}-act"}
      navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/runs/#{@item.run.number}"}
      class="q-act"
      aria-label={gettext("Open %{run}", run: row_title(@item.run))}
    >
      {gettext("Open")}
    </.link>
    """
  end

  defp attention_act(%{item: %{kind: :behind, compare: compare}} = assigns)
       when is_binary(compare) do
    ~H"""
    <.link
      id={"#{@item.id}-act"}
      navigate={@item.compare}
      class="q-act"
      aria-label={gettext("What changed for %{run}", run: row_title(@item.run))}
    >
      {gettext("What changed")}
    </.link>
    """
  end

  defp attention_act(%{item: %{kind: kind}} = assigns) when kind in [:quiet, :behind] do
    ~H"""
    <.link
      id={"#{@item.id}-act"}
      navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/runs/#{@item.run.number}"}
      class="q-act"
      aria-label={gettext("Open %{run}", run: row_title(@item.run))}
    >
      {gettext("Open")}
    </.link>
    """
  end

  defp attention_act(%{item: %{kind: :enforce}} = assigns) do
    ~H"""
    <%= cond do %>
      <% !@can_set_mode? -> %>
        <.link
          id={"#{@item.id}-act"}
          navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/policy"}
          class="q-act"
        >
          {gettext("Open policy")}
        </.link>
      <% @item.uncovered == 0 -> %>
        <.link
          id={"#{@item.id}-act"}
          navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/policy?confirm=enforce"}
          class="q-act"
        >
          {gettext("Set to enforce")}
        </.link>
      <% true -> %>
        <.link
          id={"#{@item.id}-act"}
          navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/policy"}
          class="q-act"
        >
          {gettext("Review")}
        </.link>
    <% end %>
    """
  end

  defp attention_act(%{item: %{kind: :idle_key}} = assigns) do
    ~H"""
    <.link
      id={"#{@item.id}-act"}
      navigate={
        ~p"/#{@scope.organisation}/#{@scope.workspace}/machines/#{@item.key.node.public_id}/access-key/keys/#{@item.key.key_id}/revoke"
      }
      class="q-act"
      aria-label={gettext("Revoke %{key}", key: @item.key.label)}
    >
      {gettext("Revoke")}
    </.link>
    """
  end

  attr :version, :any, required: true

  defp version_word(%{version: %{n: _}} = assigns) do
    ~H"""
    <.link :if={@version[:path]} navigate={@version.path} class="q-ver">v{@version.n}</.link>
    <span :if={!@version[:path]} class="q-ver q-ver-plain">v{@version.n}</span>
    """
  end

  defp version_word(assigns) do
    ~H"""
    <span class="text-faint">{gettext("another configuration")}</span>
    """
  end

  attr :at, :any, required: true

  # Seconds since a moment, ticking in the browser on the server's clock.
  defp since(assigns) do
    assigns = assign(assigns, :now, DateTime.utc_now())

    ~H"""
    <time
      data-tick="seconds"
      data-time-zone={Format.time_zone()}
      data-since={iso(@at)}
      data-now={iso(@now)}
      aria-live="off"
      class="tabular-nums"
    >{format_seconds(max(DateTime.diff(@now, @at, :second), 0))}</time>
    """
  end

  # The destination as shown (`shown_destination/1`), whole, for a cut subject's title.
  defp destination_title(%{tool: tool} = d) when is_binary(tool),
    do:
      gettext("%{destination}, a host the tool %{tool} serves",
        destination: destination_words(d),
        tool: tool
      )

  defp destination_title(d), do: destination_words(d)

  # A request to the run API has no port, and a space before its path.
  defp destination_words(%{port: nil, host: host, path: path}) when path not in [nil, ""],
    do: "#{host} #{path}"

  defp destination_words(%{port: nil, host: host}), do: "#{host}"
  defp destination_words(%{host: host, port: port, path: path}), do: "#{host}:#{port}#{path}"

  defp port_words(%{port: nil}), do: ""
  defp port_words(%{port: port}), do: ":#{port}"

  # A run marked lost when nothing was heard, which a heartbeat still revives, or one
  # whose exit said it was lost (`Apiary.Runs.Fold`): its machine stopped responding, or
  # the run's end was never recorded. Only the second has an exit time. A run the check
  # marked for its silence, or for three heartbeat intervals, stopped responding too; one
  # past its deadline or never attached never posted its exit.
  defp lost_words(%{exited_at: nil} = run) do
    if machine_silent?(run),
      do: gettext("Lost, machine stopped responding"),
      else: gettext("Lost, never posted its exit")
  end

  defp lost_words(%{reason: "session_lost"}), do: gettext("Lost, machine stopped responding")
  defp lost_words(_run), do: gettext("Lost, end not recorded")

  # Whether the lost-run check marked `run`, which has no exit, because its machine sent
  # nothing: for its silence, or for three heartbeat intervals, and not past its deadline
  # or never attached (`lost_tip/1`).
  defp machine_silent?(run),
    do: silenced?(run) or not (lost_past_backstop?(run) or lost_unattached?(run))

  # A run lost with no exit, by the rule the lost-run check applied (`Apiary.Runs.Liveness`),
  # told from the stored run alone: ended for a silence of 600 s, which frees its slot
  # (`silenced_at`, `Apiary.Dispatches.RunEnd`), whether three heartbeat intervals marked
  # it lost before; past the deadline its attach set for its end (`backstop_at`), however
  # recently it beat; never attached by its `attach_by`; or silent for three heartbeat
  # intervals.
  defp lost_tip(%{exited_at: nil} = run) do
    cond do
      silenced?(run) ->
        unchanged(
          gettext("The run's machine sent nothing for 10 minutes, so the run was marked lost."),
          run
        )

      lost_past_backstop?(run) ->
        gettext(
          "Qory Apiary received no exit within %{duration} after the gateway took the run, so it marked the run lost. The run may still be running; only its exit changes this record now.",
          duration: backstop_words(run)
        )

      lost_unattached?(run) ->
        gettext(
          "It never started: its gateway did not pick it up in the time it was given, and now it can't."
        )

      true ->
        gettext("The run's machine stopped responding. If it responds again, the run goes on.")
    end
  end

  defp lost_tip(%{reason: "session_lost"} = run),
    do: unchanged(gettext("The run's machine stopped responding during the run."), run)

  defp lost_tip(_run), do: gettext("The run's end was not recorded; how it went is not known.")

  # `line`, then that nothing in the run's target needs to change; `line` alone for a run
  # with no target.
  defp unchanged(line, %{target_path: target}) when is_binary(target),
    do: line <> " " <> gettext("Nothing in %{target} needs to change.", target: target)

  defp unchanged(line, _run), do: line

  defp lost_past_backstop?(%{lost_at: %DateTime{} = lost_at, attached_at: %DateTime{}} = run),
    do: Apiary.Runs.Liveness.past_backstop?(run, lost_at)

  defp lost_past_backstop?(_run), do: false

  defp silenced?(run), do: match?(%DateTime{}, Map.get(run, :silenced_at))

  # The time the run had for its end, from its attach to its backstop: the one its attach
  # set, as each next session of a shared run moved it.
  defp backstop_words(%{backstop_at: backstop_at, attached_at: attached_at}),
    do: duration_words(DateTime.diff(backstop_at, attached_at, :second))

  @doc """
  A duration of `seconds`, in whole minutes, in hours and minutes from 60 minutes on:
  87,300 s reads "24 hours and 15 minutes", 4,500 s "1 hour and 15 minutes", 2,100 s
  "35 minutes".
  """
  @spec duration_words(integer) :: String.t()
  def duration_words(seconds) when is_integer(seconds) do
    minutes = div(seconds, 60)
    hours = div(minutes, 60)
    rest = rem(minutes, 60)

    cond do
      hours == 0 ->
        minute_words(rest)

      rest == 0 ->
        hour_words(hours)

      true ->
        gettext("%{hours} and %{minutes}", hours: hour_words(hours), minutes: minute_words(rest))
    end
  end

  defp hour_words(hours),
    do: ngettext("%{number} hour", "%{number} hours", hours, number: Format.number(hours))

  defp minute_words(minutes),
    do: ngettext("%{number} minute", "%{number} minutes", minutes, number: Format.number(minutes))

  defp lost_unattached?(%{
         run_key_issued_at: %DateTime{},
         attached_at: nil,
         attach_by: %DateTime{} = attach_by,
         lost_at: %DateTime{} = lost_at
       }),
       do: DateTime.compare(lost_at, attach_by) == :gt

  defp lost_unattached?(_run), do: false

  defp mode_tip,
    do:
      gettext(
        "Enforce: a connection no rule allows is denied. Observe: it is let through and recorded. A deny rule holds in either mode."
      )

  defp times(n), do: ngettext("once", "%{number} times", n, number: Format.number(n))

  defp runs_count(n), do: ngettext("%{number} run", "%{number} runs", n, number: Format.number(n))

  defp days(n), do: ngettext("%{number} day", "%{number} days", n, number: Format.number(n))

  @doc """
  The title a run gave (`ApiaryWeb.RunComponents.given_title/1`), else its command line,
  else "Run" and its number: what a row calls it, as plain text for a tooltip or a label, shown as
  a text Forager sent is (`Apiary.ExternalText.line/1`). A title or a command line with
  nothing left to show, or only whitespace, is none (`Apiary.ExternalText.present/1`).
  """
  def row_title(run),
    do: shown_title(run) || shown_command(run) || gettext("Run %{run}", run: run.number)

  # The title a run gave, as a page shows it; nil where it gave none, or one with nothing
  # left to show, or only whitespace.
  defp shown_title(run), do: shown(given_title(run))

  # A run's command line, as a page shows it, cut to 40 characters; nil where it has none,
  # or one with nothing left to show, or only whitespace.
  defp shown_command(%{command: command, args: args}) when is_binary(command) do
    case shown(Enum.join([command | args || []], " ")) do
      nil -> nil
      line -> if String.length(line) > 40, do: String.slice(line, 0, 39) <> "…", else: line
    end
  end

  defp shown_command(_run), do: nil

  defp shown(text), do: Apiary.ExternalText.present(text)

  ## Active targets

  @doc """
  The targets with the most runs over the chart's days, one line each: the target (the
  title), its last run as a dot and when, with a word only when it is running or ended
  badly, its runs a day as a sparkline and their count, and its denied attempts. `rows`
  is nil while the read is in flight; `quiet_ids` are the alive runs gone quiet.
  """
  attr :id, :string, default: "overview-targets"

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :rows, :any, required: true, doc: "nil while loading"
  attr :targets, :integer, default: 0, doc: "how many targets the workspace has"
  attr :quiet_ids, :any, default: MapSet.new()
  attr :days, :integer, default: 14

  def active_targets(assigns) do
    ~H"""
    <section
      id={@id}
      class="q-blk q-ov-rep"
      aria-labelledby={"#{@id}-h"}
      aria-busy={to_string(is_nil(@rows))}
    >
      <div class="q-band">
        <h2 id={"#{@id}-h"}>{gettext("Active targets")}</h2>
        <span :if={@rows} class="q-band-n">{Format.number(length(@rows))}</span>
        <span class="q-band-hint">
          {ngettext("the most runs in %{number} day", "the most runs in %{number} days", @days,
            number: Format.number(@days)
          )}
        </span>
      </div>
      <ul :if={is_nil(@rows)} class="q-rows" aria-hidden="true">
        <li :for={n <- 1..4} class="q-rr">
          <span class={["skeleton q-skel-line", if(rem(n, 2) == 0, do: "w-40", else: "w-28")]}></span>
          <span class="skeleton q-skel-line w-24"></span>
          <span class="skeleton q-skel-line w-24"></span>
          <span></span>
        </li>
      </ul>
      <p :if={@rows == []} id={"#{@id}-none"} class="q-blk-none">
        {ngettext(
          "No run named a target in the last %{number} day.",
          "No run named a target in the last %{number} days.",
          @days,
          number: Format.number(@days)
        )}
      </p>
      <ul :if={@rows not in [nil, []]} id={"#{@id}-list"} class="q-rows">
        <li :for={row <- @rows} id={"active-#{row.id}"}>
          <.link
            navigate={ApiaryWeb.TargetComponents.target_path(@scope, row)}
            class="q-rr"
          >
            <span class="q-rr-p">
              <.target_name
                system={row.system}
                path={row.path}
                shared={if row.shared?, do: MapSet.new([row.path]), else: MapSet.new()}
              />
            </span>
            <span class="q-rr-last">
              <.last_run
                :if={row.last}
                run={row.last}
                quiet={MapSet.member?(@quiet_ids, row.last.id)}
              />
            </span>
            <span class="q-rr-sp">
              <.sparkline values={row.days} />
              <span class="q-rr-n">
                {ngettext("%{number} run", "%{number} runs", row.runs,
                  number: Format.number(row.runs)
                )}
              </span>
            </span>
            <span class="q-rr-den">
              <span :if={row.denied > 0} class="inline-flex items-center gap-1">
                <.icon name="hero-no-symbol-micro" class="size-3 text-error" />
                {ngettext("%{number} denied", "%{number} denied", row.denied,
                  number: Format.number(row.denied)
                )}
              </span>
            </span>
          </.link>
        </li>
      </ul>
      <.link
        id={"#{@id}-all"}
        navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/targets"}
        class="q-more"
      >
        {ngettext("All %{number} target", "All %{number} targets", @targets,
          number: Format.number(@targets)
        )}
        <.icon name="hero-arrow-right-micro" class="size-3.5" />
      </.link>
    </section>
    """
  end

  @doc """
  A run's state as a dot, with its word only when the run needs a look (running, ended
  badly) or was cancelled, grey; a run that completed is its dot, and a screen reader hears
  the word. A cancelling run (`ApiaryWeb.RunCancelComponents.cancelling?/1`) has "Cancelling" for its
  word. Then when it started.
  """
  attr :run, :map, required: true
  attr :quiet, :boolean, default: false

  def last_run(assigns) do
    assigns =
      assign(assigns,
        tone: if(assigns.quiet, do: "quiet", else: assigns.run.state),
        said?: assigns.run.state not in ["completed", "pending"],
        word:
          if(Apiary.Runs.Cancel.cancelling?(assigns.run),
            do: gettext("Cancelling"),
            else: state_label(assigns.run.state, Map.get(assigns.run, :qory_paused, false))
          )
      )

    ~H"""
    <span class={["q-rs", "q-rs-#{@tone}"]}>
      <span class="q-rs-dot" aria-hidden="true"></span>
      <span class={if(@said?, do: "q-rs-w", else: "sr-only")}>{@word}</span>
    </span>
    <.relative_time at={@run.started_at || @run.inserted_at} class="q-rs-t" />
    """
  end

  ## The fourteen-day chart

  @slots 14
  @top 22
  @h_runs 104
  @gap 30
  @h_den 36
  @axis 20

  @doc """
  Two plots on one day axis: runs per day above, denied attempts per day below, fourteen
  columns each, today last and in ink, each runs column with a Paused part at its base on
  a day with paused runs. `days` is a list of fourteen maps `%{day:, runs:, alive:,
  ended_well:, cancelled:, paused:, ended_badly:, denied:}`, oldest first, zeros filled in by the
  caller.
  `width` is the drawing's width in pixels, as the `DaysChart` hook measured it, so its
  words are never scaled; `table?` shows the table twin instead of the drawing.
  """
  attr :id, :string, required: true
  attr :days, :list, required: true
  attr :today, :any, required: true

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :table?, :boolean, default: false
  attr :width, :integer, default: 640

  def days_chart(assigns) do
    days = assigns.days
    w = assigns.width
    slot_w = w / @slots
    col = min(26, Float.round(slot_w * 0.64, 1))
    every = if w < 420, do: 4, else: if(w < 720, do: 3, else: 2)
    total = days |> Enum.map(& &1.runs) |> Enum.sum()
    denied = days |> Enum.map(& &1.denied) |> Enum.sum()
    max_runs = days |> Enum.map(& &1.runs) |> Enum.max(fn -> 0 end)
    max_den = days |> Enum.map(& &1.denied) |> Enum.max(fn -> 0 end)
    peak = Enum.find(days, &(&1.runs == max_runs))
    title = gettext("Runs per day")

    assigns =
      assign(assigns,
        total: total,
        title: title,
        paused?: Enum.any?(days, &(&1.paused > 0)),
        max_runs: max_runs,
        max_den: max_den,
        height: @top + @h_runs + @gap + @h_den + @axis,
        label: chart_label(total, denied, peak, max_runs, assigns.today),
        indexed: Enum.with_index(days),
        w: w,
        col: col,
        every: every,
        slot_w: slot_w,
        slots: @slots,
        top: @top,
        h_runs: @h_runs,
        gap: @gap,
        h_den: @h_den,
        axis: @axis
      )

    ~H"""
    <div
      id={@id}
      class={["q-chart", @total == 0 && "q-chart-empty"]}
      phx-hook="DaysChart"
      data-table={if @table?, do: "1", else: "0"}
      data-width={@w}
    >
      <%= if @table? do %>
        <div
          id={"#{@id}-plot"}
          class="q-chart-table overflow-x-auto"
          tabindex="0"
          role="region"
          aria-label={gettext("Runs and denied attempts per day")}
        >
          <table class="table">
            <thead>
              <tr>
                <th scope="col">{gettext("Day")}</th>
                <th scope="col" class="q-num">{gettext("Runs")}</th>
                <th scope="col" class="q-num">{gettext("Ended well")}</th>
                <th scope="col" class="q-num">{gettext("Cancelled")}</th>
                <th scope="col" class="q-num">{gettext("Stopped")}</th>
                <th scope="col" class="q-num">{gettext("Denied attempts")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={day <- @days} id={"#{@id}-row-#{Date.to_iso8601(day.day)}"}>
                <td class="q-hot">{day_label(day.day, @today)}</td>
                <td class="q-num">{day.runs}</td>
                <td class="q-num">{day.ended_well}</td>
                <td class="q-num">{day.cancelled}</td>
                <td class="q-num">{day.paused}</td>
                <td class={["q-num", day.denied > 0 && "q-hot"]}>{day.denied}</td>
              </tr>
            </tbody>
          </table>
        </div>
      <% else %>
        <svg
          id={"#{@id}-plot"}
          viewBox={"0 0 #{@w} #{@height}"}
          width={@w}
          height={@height}
          role="group"
          aria-label={@label}
          xmlns="http://www.w3.org/2000/svg"
        >
          <%!-- The legend of the Paused part follows the title as the browser lays it out;
            each day's label already reads its paused runs, so the legend is hidden from screen
            readers. --%>
          <text class="q-ttl" x="0" y="12" phx-no-format>{@title}<tspan :if={@paused?} dx="8" class="q-legend-paused" aria-hidden="true">■</tspan><tspan :if={@paused?} dx="4" class="q-legend" aria-hidden="true">{gettext("stopped")}</tspan></text>
          <text :if={@max_runs > 0} class="q-max" x={@w} y="12" text-anchor="end">
            {gettext("max %{max}", max: Format.number(@max_runs))}
          </text>
          <text class="q-ttl" x="0" y={@top + @h_runs + @gap - 10}>
            {gettext("Denied attempts per day")}
          </text>
          <text
            :if={@max_den > 0}
            class="q-max"
            x={@w}
            y={@top + @h_runs + @gap - 10}
            text-anchor="end"
          >
            {gettext("max %{max}", max: Format.number(@max_den))}
          </text>
          <%= for {day, i} <- @indexed do %>
            <.link
              navigate={day_path(@scope, day)}
              data-day={Date.to_iso8601(day.day)}
              data-label={day_label(day.day, @today)}
              data-runs={runs_tip(day)}
              data-den={denied_count(day.denied)}
              aria-label={slot_label(day, @today)}
            >
              <rect
                class="q-slot"
                x={fmt(i * @slot_w + 1)}
                y="0"
                width={fmt(@slot_w - 2)}
                height={@height - @axis + 2}
                rx="4"
              />
              <.column
                cx={(i + 0.5) * @slot_w}
                col={@col}
                base={@top + @h_runs}
                value={day.runs}
                max={@max_runs}
                plot={@h_runs}
                paused={day.paused}
                class={["q-col-runs", Date.compare(day.day, @today) == :eq && "q-col-today"]}
              />
              <.column
                cx={(i + 0.5) * @slot_w}
                col={@col}
                base={@top + @h_runs + @gap + @h_den}
                value={day.denied}
                max={@max_den}
                plot={@h_den}
                class="q-col-den"
              />
            </.link>
            <text
              :if={(rem(i, @every) == 0 and i <= @slots - 1 - @every) or i == @slots - 1}
              class={["q-ax", i == @slots - 1 && "q-ax-today"]}
              x={fmt(axis_x(i, @slot_w, @slots))}
              y={@height - 5}
              text-anchor={axis_anchor(i, @slots)}
            >
              {day_label(day.day, @today)}
            </text>
          <% end %>
          <line class="q-base" x1="0" x2={@w} y1={@top + @h_runs} y2={@top + @h_runs} />
          <line
            class="q-base"
            x1="0"
            x2={@w}
            y1={@top + @h_runs + @gap + @h_den}
            y2={@top + @h_runs + @gap + @h_den}
          />
        </svg>
      <% end %>
      <%!-- What the day's name already says, drawn; nothing for a screen reader here. --%>
      <div class="q-chart-tt" aria-hidden="true" phx-update="ignore" id={"#{@id}-tip"}></div>
    </div>
    """
  end

  # The first label starts at the axis's left edge and the last ends at its right, so no
  # word is cut; the others sit under their column.
  defp axis_x(0, _slot_w, _slots), do: 0
  defp axis_x(i, slot_w, slots) when i == slots - 1, do: slots * slot_w
  defp axis_x(i, slot_w, _slots), do: (i + 0.5) * slot_w

  defp axis_anchor(0, _slots), do: "start"
  defp axis_anchor(i, slots) when i == slots - 1, do: "end"
  defp axis_anchor(_i, _slots), do: "middle"

  attr :cx, :float, required: true
  attr :col, :any, default: 22
  attr :base, :integer, required: true
  attr :value, :integer, required: true
  attr :paused, :integer, default: 0
  attr :max, :integer, required: true
  attr :plot, :integer, required: true
  attr :class, :any, default: nil

  # A column at most 26 px wide, rounded at the top, square at the baseline; a 2 px stub
  # for a day with nothing, so the day is visibly there and visibly empty.
  defp column(%{value: value, max: max, paused: 0} = assigns) when value > 0 and max > 0 do
    h = col_height(value, max, assigns.plot)

    assigns =
      assign(assigns, :d, column_d(assigns.cx - assigns.col / 2, assigns.base, h, assigns.col))

    ~H"""
    <path class={@class} d={@d} />
    """
  end

  # A runs column with paused runs: the same outline in two parts, the Paused part from
  # the baseline, `paused / value` of the height, at least 2 px but at most 1 px less
  # than the column, and the rest above it. The Paused part is the whole column only when
  # every run paused. The Paused part stops 1 px short of the rest, so a 1 px gap that
  # shows the background behind the column separates the two hues. A 2 px column has no
  # room for 1 px of each part and the gap: its parts meet.
  defp column(%{value: value, max: max, paused: paused} = assigns)
       when value > 0 and max > 0 and paused > 0 do
    h = col_height(value, max, assigns.plot)
    p = if paused >= value, do: h, else: min(max(round(paused / value * h), 2), h - 1)
    top = if h >= 3, do: p - 1, else: p
    x = assigns.cx - assigns.col / 2
    col = assigns.col
    base = assigns.base

    assigns =
      assign(assigns,
        rest: if(p < h, do: part_d(x, base, h, col, p, h)),
        paused_d: if(p == h, do: column_d(x, base, h, col), else: part_d(x, base, h, col, 0, top))
      )

    ~H"""
    <path :if={@rest} class={@class} d={@rest} />
    <path class="q-col-paused" d={@paused_d} />
    """
  end

  defp column(assigns) do
    assigns =
      assign(assigns,
        x1: fmt(assigns.cx - assigns.col / 2),
        x2: fmt(assigns.cx + assigns.col / 2)
      )

    ~H"""
    <line class="q-stub" x1={@x1} x2={@x2} y1={@base - 1} y2={@base - 1} />
    """
  end

  defp col_height(value, max, plot), do: max(round(value / max * plot), 2)

  # The outline of a column `h` high from `base`, its left edge at `x`.
  defp column_d(x, base, h, col) do
    r = min(4, h)
    y = base - h

    "M#{fmt(x)} #{base}V#{fmt(y + r)}a#{r} #{r} 0 0 1 #{r} -#{r}h#{fmt(col - 2 * r)}a#{r} #{r} 0 0 1 #{r} #{r}V#{base}z"
  end

  # The part of that outline from `lo` to `hi` px above `base`. Where an edge of the part
  # lies in the rounded corners, it runs from arc to arc, so the two parts of a column
  # meet on one line and keep the outline.
  defp part_d(x, base, h, col, lo, hi) do
    r = min(4, h)
    corner = h - r

    left = fn t -> fmt(x + inset(t, corner, r)) end
    right = fn t -> fmt(x + col - inset(t, corner, r)) end

    up =
      cond do
        hi <= corner -> "V#{base - hi}"
        lo < corner -> "V#{base - corner}A#{r} #{r} 0 0 1 #{left.(hi)} #{base - hi}"
        true -> "A#{r} #{r} 0 0 1 #{left.(hi)} #{base - hi}"
      end

    down =
      cond do
        hi <= corner -> "V#{base - lo}"
        lo < corner -> "A#{r} #{r} 0 0 1 #{fmt(x + col)} #{base - corner}V#{base - lo}"
        true -> "A#{r} #{r} 0 0 1 #{right.(lo)} #{base - lo}"
      end

    "M#{left.(lo)} #{base - lo}#{up}H#{right.(hi)}#{down}z"
  end

  # How far a column's side is in from its edge `t` px above the base: none below the
  # corners, which start `corner` px up, then along a corner's arc of radius `r`.
  defp inset(t, corner, _r) when t <= corner, do: 0.0

  defp inset(t, corner, r) do
    dy = t - corner
    r - :math.sqrt(r * r - dy * dy)
  end

  defp fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 2)
  defp fmt(x), do: Integer.to_string(x)

  defp day_path(scope, %{day: day}) do
    iso = Date.to_iso8601(day)
    params = %{"from" => iso, "to" => iso}
    params = if Map.get(day, :denied, 0) > 0, do: Map.put(params, "denials", "1"), else: params
    ~p"/#{scope.organisation}/#{scope.workspace}/runs?#{params}"
  end

  @doc "\"7 Sept\", or \"Today\" for the day the reader is living in."
  def day_label(day, today) do
    if Date.compare(day, today) == :eq,
      do: gettext("Today"),
      else: Format.short_date(day)
  end

  # A day's runs in its tooltip, "6 runs", and "6 runs, 1 stopped" for a day with a paused
  # run, which reads Stopped.
  defp runs_tip(%{runs: runs, paused: paused}) when paused > 0 do
    ngettext("%{runs}, %{number} stopped", "%{runs}, %{number} stopped", paused,
      runs: runs_count(runs),
      number: Format.number(paused)
    )
  end

  defp runs_tip(day), do: runs_count(day.runs)

  defp denied_count(n) do
    ngettext("%{number} denied attempt", "%{number} denied attempts", n, number: Format.number(n))
  end

  defp slot_label(%{runs: 0} = day, today) do
    gettext("%{day}: no runs, %{denied}, open that day's runs",
      day: day_label(day.day, today),
      denied: denied_count(day.denied)
    )
  end

  defp slot_label(day, today) do
    if Date.compare(day.day, today) == :eq do
      gettext(
        "%{day}: %{runs} (%{well} ended well, %{cancelled} cancelled, %{paused} stopped, %{other} alive or ended badly), %{denied}, open that day's runs",
        day: day_label(day.day, today),
        runs: runs_count(day.runs),
        well: Format.number(day.ended_well),
        cancelled: Format.number(day.cancelled),
        paused: Format.number(day.paused),
        other: Format.number(day.alive + day.ended_badly),
        denied: denied_count(day.denied)
      )
    else
      gettext(
        "%{day}: %{runs} (%{well} ended well, %{cancelled} cancelled, %{paused} stopped, %{bad} ended badly), %{denied}, open that day's runs",
        day: day_label(day.day, today),
        runs: runs_count(day.runs),
        well: Format.number(day.ended_well),
        cancelled: Format.number(day.cancelled),
        paused: Format.number(day.paused),
        bad: Format.number(day.ended_badly),
        denied: denied_count(day.denied)
      )
    end
  end

  defp chart_label(0, _denied, _peak, _max, _today), do: gettext("No run in the last 14 days.")

  defp chart_label(total, denied, peak, max_runs, today) do
    gettext("%{runs} and %{denied} in 14 days; most runs on %{peak}, %{max}.",
      runs: runs_count(total),
      denied: denied_count(denied),
      peak: if(peak, do: peak_word(peak.day, today), else: gettext("no day")),
      max: Format.number(max_runs)
    )
  end

  defp peak_word(day, today),
    do: if(Date.compare(day, today) == :eq, do: gettext("today"), else: day_label(day, today))

  ## Guard

  @doc """
  Guard, a few lines of key and value, each with a muted detail under it and the one link
  that opens more: the policy's mode and the version in force, the targets that have
  rules, and retention. `policy` is nil while its read is in flight and absent where
  `security` is off, which leaves the retention line alone, under the heading Retention.
  """
  attr :id, :string, default: "overview-guard"

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :security?, :boolean, required: true
  attr :policy, :any, default: nil
  attr :policy_failed?, :boolean, default: false
  attr :workspace, :map, required: true

  attr :retention, :any,
    required: true,
    doc: "nil while loading, else the last retention run or none"

  def guard(assigns) do
    ~H"""
    <section id={@id} class="q-blk q-ov-grd" aria-labelledby={"#{@id}-h"}>
      <div class="q-band">
        <h2 id={"#{@id}-h"}>{if @security?, do: gettext("Guard"), else: gettext("Retention")}</h2>
      </div>
      <div class={["q-gl", !@security? && "q-gl-one"]}>
        <div :if={@security?} id="overview-policy" class="q-gr">
          <span class="q-gr-k">{gettext("Policy")}</span>
          <%= cond do %>
            <% @policy_failed? -> %>
              <span class="q-gr-v q-faint">{gettext("n/a")}</span>
              <span></span>
              <span class="q-gr-d" id="policy-error">{not_loaded()}</span>
            <% is_nil(@policy) -> %>
              <span class="skeleton q-skel-line w-24"></span>
              <span></span>
              <span class="skeleton q-skel-line q-gr-d w-3/4"></span>
            <% true -> %>
              <%!-- A workspace with no policy version yet shows no mode: its machines use
                   their local policy. --%>
              <span class="q-gr-v" id="overview-policy-version">
                <span :if={@policy.summary.managed?}>
                  {mode_word(@policy.summary.mode)}<span :if={@policy.version}> · v{@policy.version.version}</span>
                </span>
              </span>
              <.link
                id="overview-policy-open"
                navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/policy"}
                class="q-do"
              >
                {gettext("Open")}
              </.link>
              <span :if={@policy.summary.managed?} class="q-gr-d" id="overview-policy-mode">
                {policy_detail(@policy)}
              </span>
          <% end %>
        </div>
        <div :if={@security? && @policy && !@policy_failed?} id="overview-own" class="q-gr">
          <span class="q-gr-k">{gettext("Target rules")}</span>
          <span class="q-gr-v">
            {ngettext("%{number} target", "%{number} targets", @policy.with_rules,
              number: Format.number(@policy.with_rules)
            )}
          </span>
          <.link
            id="overview-own-review"
            navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/policy/targets"}
            class="q-do"
          >
            {gettext("Review")}
          </.link>
          <span class="q-gr-d">
            <.rich text={own_detail(@scope, @policy)} />
          </span>
        </div>
        <div id="overview-retention" class="q-gr">
          <span class="q-gr-k">{gettext("Retention")}</span>
          <span class="q-gr-v" id="overview-retention-setting">{retention_value(@workspace)}</span>
          <.link
            id="overview-retention-settings"
            navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/settings/runs"}
            class="q-do"
          >
            {gettext("Change")}
          </.link>
          <span :if={is_nil(@retention)} class="skeleton q-skel-line q-gr-d w-3/4"></span>
          <span :if={@retention} class="q-gr-d" id="overview-retention-last">
            <%= cond do %>
              <% not retention_set?(@workspace) -> %>
                {gettext("Nothing is pruned: runs, events and log output stay.")}
              <% @retention == [] -> %>
                {gettext("No prune has run yet. The job runs every day.")}
              <% match?([%{runs_pruned: 0} | _], @retention) -> %>
                {nothing_pruned(hd(@retention))}
              <% true -> %>
                <.rich text={pruned(hd(@retention))} />
            <% end %>
          </span>
        </div>
      </div>
    </section>
    """
  end

  defp mode_word("enforce"), do: gettext("enforce")
  defp mode_word("observe"), do: gettext("observe")
  defp mode_word(mode), do: mode

  defp policy_detail(%{version: %{rendered_at: at}} = policy) do
    [
      ngettext(
        "In force since %{date}; %{following} of %{targets} follows it.",
        "In force since %{date}; %{following} of %{targets} follow it.",
        policy.following,
        date: Format.short_date(at),
        following: Format.number(policy.following),
        targets:
          ngettext("%{number} target", "%{number} targets", policy.targets,
            number: Format.number(policy.targets)
          )
      ),
      review_detail(policy.suggestions)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp policy_detail(policy),
    do:
      ngettext(
        "%{following} of %{targets} follows it.",
        "%{following} of %{targets} follow it.",
        policy.following,
        following: Format.number(policy.following),
        targets:
          ngettext("%{number} target", "%{number} targets", policy.targets,
            number: Format.number(policy.targets)
          )
      )

  defp review_detail(%{hosts: hosts, targets: targets}) when hosts > 0 do
    ngettext(
      "%{number} declared host to review in %{targets}.",
      "%{number} declared hosts to review in %{targets}.",
      hosts,
      number: Format.number(hosts),
      targets:
        ngettext("%{number} target", "%{number} targets", targets, number: Format.number(targets))
    )
  end

  defp review_detail(_suggestions), do: nil

  # Who sets a mode of their own: none, the one by name, or how many and which modes.
  defp own_detail(_scope, %{own: []}), do: gettext("Every target follows the workspace's mode.")

  defp own_detail(scope, %{own: [%{target: target, own_mode: "observe"}]} = policy),
    do:
      rich_gettext("%{target} observes; the rest follow the workspace.",
        target: own_link(scope, target, policy[:shared])
      )

  defp own_detail(scope, %{own: [%{target: target}]} = policy),
    do:
      rich_gettext("%{target} enforces; the rest follow the workspace.",
        target: own_link(scope, target, policy[:shared])
      )

  defp own_detail(_scope, %{own: own}) do
    observe = Enum.count(own, &(&1.own_mode == "observe"))

    gettext("%{own} override the mode: %{observe} observe, %{enforce} enforce.",
      own:
        ngettext("%{number} target", "%{number} targets", length(own),
          number: Format.number(length(own))
        ),
      observe: Format.number(observe),
      enforce: Format.number(length(own) - observe)
    )
  end

  # The target's Policy tab, the target named in its notation: its system in its name only
  # where its path is `shared` (the policy's read says).
  defp own_link(scope, target, shared) do
    assigns = %{scope: scope, target: target, shared: shared}

    ~H"""
    <.link
      navigate={ApiaryWeb.TargetComponents.target_path(@scope, @target, ["policy"])}
      class="q-mono hover:underline"
    >{shown_target_label(@target.system, @target.path, @shared)}</.link>
    """
  end

  # The setting in a few words: how long log output is kept, else events, else all of it.
  defp retention_value(%{events_retention_days: nil, log_retention_days: nil}),
    do: gettext("Everything is kept")

  defp retention_value(%{log_retention_days: log}) when is_integer(log),
    do: gettext("%{days} of log output", days: days(log))

  defp retention_value(%{events_retention_days: events}),
    do: gettext("%{days} of events", days: days(events))

  defp retention_set?(workspace),
    do: is_integer(workspace.events_retention_days) or is_integer(workspace.log_retention_days)

  defp prune_day(run), do: Format.short_date(run.finished_at || run.started_at)

  defp nothing_pruned(run),
    do: gettext("Nothing was old enough to prune on %{date}.", date: prune_day(run))

  # The last prune: when, how many runs, and whether it finished.
  defp pruned(run) do
    runs = runs_count(run.runs_pruned)

    if run.complete,
      do: rich_gettext("%{date} pruned %{runs}.", date: prune_day(run), runs: runs),
      else:
        rich_gettext("%{date} pruned %{runs}; not finished, the next daily job goes on.",
          date: prune_day(run),
          runs: runs
        )
  end

  defp not_loaded,
    do:
      gettext(
        "This could not be loaded. Reload the page; if it keeps happening, Qory Apiary's log has the reason."
      )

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
  edition may hide them), leaves the box out, and only the line under it stays.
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
    <p :if={!@landed} class="q-onb-after">
      {gettext(
        "Runs, targets and the policy fill in once the first run lands; until then there is nothing to glance at."
      )}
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
    assigns = assign(assigns, :words, no_run_words(cause, assigns.choice, assigns.item))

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
  # (level 5) and not locked; model_gone only where that choice names a model, whose
  # effort is then the part no longer offered. The other causes of the claim have no fix
  # on the set-up's steps.
  defp no_run_words(:inputs_invalid, _choice, _item),
    do:
      gettext(
        "Shorten the line in Say hi to your agent, then press Run the test. The line breaks a rule for the agent's input, such as its size limit."
      )

  # Either way the claim ends a run secrets_not_allowed, a key of the gateway made without
  # stored secrets or a model key that may not be sealed for it, the instance's gateway
  # passes: its key allows them, and a key of either chain may be sealed for it.
  defp no_run_words(:secrets_not_allowed, _choice, item),
    do:
      rich_gettext(
        "Set the run's pool to go through the Qory Gateway in the pool's Settings, or %{contact_support} with work item #%{number}. The gateway for this run is not allowed to receive the secrets the run needs; only the Qory Gateway is.",
        contact_support: ApiaryWeb.Support.rich(mid_sentence: true),
        number: item
      )

  defp no_run_words(cause, {5, %{locked: false, model_id: model}}, _item)
       when cause in [:runtime_unserved, :key_gone, :provider_gone] or
              (cause == :model_gone and is_binary(model)),
       do: model_step_words(cause)

  # A run of a stage whose workflows share one run, whose model choices did not fit the
  # one run at its claim: its line without the values, whatever the choice in effect.
  defp no_run_words(:model_choice_missing, _choice, _item),
    do:
      gettext(
        "Run the round again. A workflow of the stage had no model, and that workflow's runtime could not use the provider that the run would start on."
      )

  defp no_run_words(:session_key_missing, _choice, _item),
    do:
      gettext(
        "Run the round again. A workflow of the stage would run on a provider that has no key in the run, or on a second API of a provider that an earlier workflow uses."
      )

  defp no_run_words(:too_many_providers, _choice, _item),
    do:
      gettext(
        "Run the round again. The workflows of the stage used more than 6 model providers, and one run takes keys of at most 6."
      )

  defp no_run_words(_cause, _choice, _item),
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

  defp model_step_words(:model_gone),
    do:
      gettext(
        "The effort chosen for this model is no longer offered. Choose another model on the Model step, then press Run the test."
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
        "The test run was lost because its machine stopped responding. Press Run the test again."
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

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(_at), do: nil
end

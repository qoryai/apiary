defmodule ApiaryWeb.OutputComponents do
  # The delivered versions of a work item as Qory Apiary shows them: the output frame of a
  # stage's tab, one row for each run that stored a version of a delivered type, and the
  # output block of a run's page, the row of the version that run stored
  # (`Apiary.OutputVersions`). A row shows one widget for each member of the version's schema,
  # labelled with the member's `title` (`Apiary.Outputs.read/2`), then where the delivery
  # of the version stands and what the adapter applied.
  #
  # A stored version is untrusted data a run wrote. Every string in it reaches the page as
  # text, which HEEx escapes, and as an external system's text where it is words
  # (`Apiary.ExternalText`); a link is drawn only for an `https` address and has
  # `rel="noopener noreferrer nofollow"`.
  #
  # The module reference leaves out this module of the `workflow_model` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.Sources.Body
  alias ApiaryWeb.Format
  alias ApiaryWeb.WorkItemComponents

  # The cut of a value of the wrong shape: characters shown, members of a list or map
  # kept and levels walked.
  @max_other 1024
  @max_members 20
  @max_depth 3

  @doc """
  The output frame: the rows (`Apiary.OutputVersions.list/4`), newest first, in a frame of a
  stage's tab, headed with the words of the type. A row has `:path`, the address of its run's
  page, nil for none, set by the page where the reader may read runs. The newest
  row of each target (`:target`, rows with none as one target) is open, and each other row is
  a closed line that opens it, with its target where the rows have more than one.

  `names` is the integration name for each row's delivery (`Apiary.OutputVersions.names/2`),
  `titles` the first column title of each row's Applied table
  (`Apiary.OutputVersions.applied_titles/1`), and `stage_names` the process version's stage
  names by id. `qory` is whether the work
  item's harness is the Qory harness (`Apiary.OutputVersions.qory_harness?/1`), which
  decides who a failed delivery sends the reader to.
  """
  attr :id, :string, required: true
  attr :type, :string, required: true, doc: "the delivered type's name"
  attr :rows, :list, required: true
  attr :open, :boolean, default: true, doc: "whether the frame is open"
  attr :names, :map, default: %{}
  attr :titles, :map, default: %{}
  attr :qory, :boolean, default: false
  attr :stage_names, :map, default: %{}
  attr :now, :any, default: nil

  def frame(assigns) do
    newest = Enum.uniq_by(assigns.rows, & &1.target)

    assigns =
      assign(assigns,
        now: assigns.now || DateTime.utc_now(),
        rows: Enum.map(assigns.rows, &{&1, &1 not in newest}),
        targets?: length(newest) > 1
      )

    ~H"""
    <section id={@id} class="q-xp-frame" aria-labelledby={"#{@id}-h"}>
      <details
        id={"#{@id}-fold"}
        class="q-xp-frame-fold"
        open={@open}
        phx-mounted={JS.ignore_attributes(["open"])}
      >
        <summary id={"#{@id}-s"}>
          <div class="q-xp-frame-h">
            <.icon name="hero-chevron-right-micro" class="q-xp-chev q-xp-frame-i size-4" />
            <h2 id={"#{@id}-h"} class="q-xp-frame-t">
              {WorkItemComponents.output_heading(@type)}
            </h2>
          </div>
          <p class="q-xp-cap">
            <.icon name="hero-information-circle-micro" class="q-xp-cap-i size-3.5" />
            <span>{gettext("Newest first")}</span>
          </p>
        </summary>
        <div class="q-xp-body">
          <div id={"#{@id}-list"} class="q-artifact-list">
            <ul class="grid gap-2">
              <.version
                :for={{row, fold} <- @rows}
                id={"#{@id}-#{row.id}"}
                row={row}
                names={@names}
                titles={@titles}
                stage_names={@stage_names}
                qory={@qory}
                fold={fold}
              >
                <:head>
                  <a :if={row.path && !fold} href={row.path} class="font-medium text-accent">
                    {run_words(row)}
                  </a>
                  <span
                    :if={!row.path || fold}
                    class={["font-medium", row.path && "opacity-0"]}
                  >
                    {run_words(row)}
                  </span>
                  <span
                    :if={fold && @targets? && row.target}
                    class="min-w-0 text-[12.5px]/5 [overflow-wrap:anywhere]"
                  >
                    <.external_text text={row.target} />
                  </span>
                  <span class="min-w-0 text-[12.5px]/5 text-muted [overflow-wrap:anywhere]">
                    {when_words(row, @stage_names, @now)}
                  </span>
                </:head>
                <:over :if={row.path && fold}>
                  <a href={row.path} class="visible font-medium text-accent">{run_words(row)}</a>
                </:over>
              </.version>
            </ul>
          </div>
        </div>
      </details>
    </section>
    """
  end

  @doc """
  The output block of a run's page, under the version list of Save the outputs: the heading
  `<Type> v<number>` and the row of the version (`Apiary.OutputVersions.for_run/4`), with
  its commits open.
  """
  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :type, :string, required: true, doc: "the delivered type's name"
  attr :names, :map, default: %{}
  attr :titles, :map, default: %{}
  attr :stage_names, :map, default: %{}
  attr :qory, :boolean, default: false, doc: "whether the work item's harness is the Qory harness"

  def block(assigns) do
    ~H"""
    <div id={@id} class="q-artifact-list">
      <ul class="grid gap-2">
        <.version
          id={"#{@id}-row"}
          row={@row}
          names={@names}
          titles={@titles}
          stage_names={@stage_names}
          qory={@qory}
        >
          <:head>
            <span class="font-medium">
              {gettext("%{type} v%{number}",
                type: WorkItemComponents.output_heading(@type),
                number: @row.number
              )}
            </span>
          </:head>
        </.version>
      </ul>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :names, :map, required: true
  attr :titles, :map, default: %{}
  attr :stage_names, :map, required: true
  attr :qory, :boolean, default: false
  attr :fold, :boolean, default: false, doc: "whether the first line opens the rest"
  slot :head, required: true
  slot :over, doc: "the link of a fold's line, drawn where the head has its words"

  # One version: its first line, then a row for each member that has a value (a member the
  # version stores as `null` is as one it does not store), the Delivered row, the Applied
  # table where the adapter's reply lists what it applied and, for a version whose run's
  # review did not pass, a sentence that says it was not sent.
  #
  # The link of a fold's line is outside the `<summary>`, as a link there would be a control
  # inside a control: a hidden line laid over the summary has the link, visible, where the
  # summary keeps the words, transparent, as the line's name for a screen reader.
  defp version(assigns) do
    ~H"""
    <li id={@id} class="relative grid gap-0.5 border-b border-base-300 pb-2 last:border-b-0">
      <%= if @fold do %>
        <details
          id={"#{@id}-fold"}
          class="q-sub-fold"
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary class="flex flex-wrap items-baseline gap-x-2 cursor-pointer">
            <.icon
              name="hero-chevron-right-micro"
              class="q-sub-chev size-3.5 -mr-1 self-center text-muted"
            />
            {render_slot(@head)}
            <.approved :if={@row.approved} />
          </summary>
          <div class="grid gap-0.5 mt-0.5">
            <.facts
              id={@id}
              row={@row}
              names={@names}
              titles={@titles}
              stage_names={@stage_names}
              qory={@qory}
            />
          </div>
        </details>
        <div
          :if={@over != []}
          class="invisible absolute inset-x-0 top-0 flex items-baseline gap-x-2"
        >
          <span class="size-3.5 -mr-1 self-center"></span>
          {render_slot(@over)}
        </div>
      <% else %>
        <div class="flex flex-wrap items-baseline gap-x-2">
          {render_slot(@head)}
          <.approved :if={@row.approved} />
        </div>
        <.facts
          id={@id}
          row={@row}
          names={@names}
          titles={@titles}
          stage_names={@stage_names}
          qory={@qory}
        />
      <% end %>
    </li>
    """
  end

  defp approved(assigns) do
    ~H"""
    <.badge color="success" class="q-wi-badge">{gettext("Approved")}</.badge>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :names, :map, required: true
  attr :titles, :map, required: true
  attr :stage_names, :map, required: true
  attr :qory, :boolean, required: true

  # What a version has under its first line.
  defp facts(assigns) do
    assigns =
      assign(assigns,
        delivered: delivered_words(assigns.row, assigns),
        applied: applied_of(assigns.row),
        members: Enum.reject(assigns.row.rows, &(&1.value == {:other, nil}))
      )

    ~H"""
    <dl class="q-prep-facts">
      <%= for {entry, place} <- Enum.with_index(@members) do %>
        <dt>{entry.title}</dt>
        <dd id={"#{@id}-m#{place}"}>
          <.widget
            primitive={entry.primitive}
            value={entry.value}
            id={"#{@id}-m#{place}"}
          />
        </dd>
      <% end %>
      <dt :if={@delivered}>{gettext("Delivered")}</dt>
      <dd :if={@delivered} id={"#{@id}-delivered"}>
        <.delivered delivered={@delivered} />
      </dd>
      <dt :if={@applied != []}>{pgettext("plain", "Applied")}</dt>
      <dd :if={@applied != []} id={"#{@id}-applied"}>
        <.applied_table entries={@applied} title={@titles[@row.id] || gettext("Item")} />
      </dd>
    </dl>
    <p :if={@row.unsent && @row.run} id={"#{@id}-unsent"} class="text-[12.5px]/5 text-muted">
      {gettext("Not sent, because the review of this version did not pass.")}
    </p>
    """
  end

  attr :primitive, :any, required: true
  attr :value, :any, required: true
  attr :id, :string, default: nil

  # One member's value by its primitive. A value of the wrong shape, which the reader marks
  # `{:other, value}`, shows as text.
  defp widget(%{value: {:other, other}} = assigns) do
    assigns = assign(assigns, text: other_words(other))

    ~H"""
    <.external_text text={@text} />
    """
  end

  defp widget(%{primitive: :commits} = assigns) do
    ~H"""
    <.commits id={@id} commits={@value} />
    """
  end

  defp widget(%{primitive: :text} = assigns) do
    ~H"""
    <WorkItemComponents.run_text value={%{text: @value}} key={:text} written />
    """
  end

  defp widget(%{primitive: :reference} = assigns) do
    ~H"""
    <.reference value={@value} />
    """
  end

  defp widget(%{primitive: :amount} = assigns) do
    ~H"""
    {Format.amount(@value)}
    """
  end

  defp widget(%{primitive: :boolean} = assigns) do
    ~H"""
    {if @value, do: gettext("Yes"), else: gettext("No")}
    """
  end

  defp widget(%{primitive: :link} = assigns) do
    ~H"""
    <.external_link href={@value} class="text-accent">{@value}</.external_link>
    """
  end

  defp widget(%{primitive: :branch} = assigns) do
    ~H"""
    <span class="font-mono"><.external_text text={@value} /></span>
    """
  end

  defp widget(%{primitive: :table} = assigns) do
    ~H"""
    <table class="q-artifact-table w-full border-collapse text-[13px]/5">
      <thead>
        <tr class="border-b border-base-300">
          <th
            :for={column <- @value.columns}
            scope="col"
            class={["py-1.5 pr-4 font-medium", right(column.primitive)]}
          >
            {column.title}
          </th>
        </tr>
      </thead>
      <tbody>
        <tr :for={cells <- @value.rows} class="border-b border-base-300 align-top last:border-b-0">
          <td
            :for={{cell, column} <- Enum.zip(cells, @value.columns)}
            class={["py-1.5 pr-4", right(column.primitive), cell(column.primitive)]}
          >
            <.widget :if={!is_nil(cell)} primitive={column.primitive} value={cell} />
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  # The titles and plain values: text sent by a run.
  defp widget(assigns) do
    ~H"""
    <.external_text text={plain_words(@value)} />
    """
  end

  attr :entries, :list, required: true
  attr :title, :string, required: true, doc: "the title of the first column"

  # The Applied table: each thing the adapter changed, with its value before and now.
  defp applied_table(assigns) do
    ~H"""
    <table class="q-artifact-table w-full border-collapse text-[13px]/5">
      <thead>
        <tr class="border-b border-base-300">
          <th scope="col" class="py-1.5 pr-4 font-medium text-left">
            <.external_text text={@title} />
          </th>
          <th scope="col" class="py-1.5 pr-4 font-medium text-right">{gettext("Before")}</th>
          <th scope="col" class="py-1.5 pr-4 font-medium text-right">{gettext("Now")}</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={entry <- @entries} class="border-b border-base-300 align-top last:border-b-0">
          <td class={["py-1.5 pr-4 text-left", cell(:reference)]}>
            <.widget primitive={:reference} value={entry.item} />
          </td>
          <td
            :for={value <- [entry.before, entry.now]}
            class={["py-1.5 pr-4 text-right", cell(value_primitive(value))]}
          >
            <.widget :if={!is_nil(value)} primitive={value_primitive(value)} value={value} />
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  # A value an adapter applied: an amount, or a line.
  defp value_primitive(%{value: _value}), do: :amount
  defp value_primitive(_line), do: :plain

  defp right(:amount), do: "text-right"
  defp right(_primitive), do: "text-left"

  # An amount stays on one line, so its column is as wide as its value; any other cell
  # breaks where it must.
  defp cell(:amount), do: "tabular-nums whitespace-nowrap"
  defp cell(_primitive), do: "[overflow-wrap:anywhere]"

  defp plain_words(value) when is_binary(value), do: value
  defp plain_words(value) when is_number(value), do: to_string(value)

  # A value of the wrong shape as text: a string as it is, any other value as JSON, of which
  # the first 1,024 characters show. The value is cut to a few members, each of a few
  # levels, before it is encoded, so a stored array of any size costs the same.
  defp other_words(value) when is_binary(value), do: String.slice(value, 0, @max_other)

  defp other_words(value),
    do: value |> bounded(0) |> Jason.encode!() |> String.slice(0, @max_other)

  defp bounded(value, depth) when is_list(value) and depth < @max_depth,
    do: value |> Enum.take(@max_members) |> Enum.map(&bounded(&1, depth + 1))

  defp bounded(value, depth) when is_map(value) and depth < @max_depth,
    do:
      value
      |> Enum.take(@max_members)
      |> Map.new(fn {key, member} -> {key, bounded(member, depth + 1)} end)

  defp bounded(value, _depth) when is_list(value) or is_map(value), do: "…"
  defp bounded(value, _depth) when is_binary(value), do: String.slice(value, 0, @max_other)
  defp bounded(value, _depth), do: value

  attr :value, :map, required: true

  # A reference: its address's path, else its collection. The path is a link where it is an
  # `https` address, else the reference links to its page where the integration has one.
  defp reference(assigns) do
    assigns = assign(assigns, link: Body.https?(assigns.value.path) && assigns.value.path)

    ~H"""
    <a
      :if={@link}
      href={@link}
      target="_blank"
      rel="noopener noreferrer nofollow"
      class="text-accent"
    >
      <.external_text text={@value.label} />
    </a>
    <.external_link :if={!@link} href={@value[:link]}>
      <.external_text text={@value.label} />
    </.external_link>
    """
  end

  attr :id, :string, required: true
  attr :commits, :map, required: true

  # The Commits entry: the count as a fold that opens on the Builds on line, the commits left out
  # and the commits, the last marked as the head.
  defp commits(assigns) do
    ~H"""
    <details
      id={"#{@id}-fold"}
      class="q-sub-fold"
      open
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <summary class="flex items-center gap-1 cursor-pointer">
        <.icon name="hero-chevron-right-micro" class="q-sub-chev size-3.5 text-muted" />
        <span>
          {ngettext("%{number} revision", "%{number} revisions", @commits.count,
            number: Format.number(@commits.count)
          )}
        </span>
      </summary>
      <ol class="grid gap-0.5 mt-1">
        <li
          :if={@commits.base}
          id={"#{@id}-base"}
          class="flex flex-wrap items-baseline gap-x-2"
        >
          <.commit commit={@commits.base} />
          <span :if={base_words(@commits.base.line)} class="text-muted">
            {base_words(@commits.base.line)}
          </span>
        </li>
        <li :if={@commits.earlier > 0} id={"#{@id}-earlier"} class="text-muted">
          {ngettext("%{number} earlier revision", "%{number} earlier revisions", @commits.earlier,
            number: Format.number(@commits.earlier)
          )}
        </li>
        <li
          :for={{entry, place} <- Enum.with_index(@commits.entries)}
          id={"#{@id}-c#{place}"}
          class="flex flex-wrap items-baseline gap-x-2"
        >
          <.commit commit={entry} />
          <span :if={step_words(entry.step)}>{step_words(entry.step)}</span>
          <.badge :if={entry.head} color="info">{gettext("Latest")}</.badge>
        </li>
      </ol>
    </details>
    """
  end

  attr :commit, :map, required: true

  # A commit's short id, a link to its page where the integration has one.
  defp commit(assigns) do
    ~H"""
    <.external_link href={@commit[:link]} class="font-mono">{short(@commit.commit)}</.external_link>
    """
  end

  defp short(commit), do: binary_part(commit, 0, 7)

  attr :delivered, :any, required: true

  # The Delivered row's value: one sentence, or a sentence and the destination's text under
  # it.
  defp delivered(%{delivered: {:text, text}} = assigns) do
    assigns = assign(assigns, text: text)

    ~H"""
    {@text}
    """
  end

  defp delivered(%{delivered: {:lines, cause, detail}} = assigns) do
    assigns = assign(assigns, cause: cause, detail: detail)

    ~H"""
    <span class="block">{@cause}</span>
    <span class="block"><.external_text text={@detail} /></span>
    """
  end

  # The Delivered row of `row`, or nil for none: `{:lines, words, detail}` for a refusal or a
  # text too long that the destination gave a reason for, and `{:text, words}` for any other
  # state. A delivery the destination answered shows its action alone: the change request's
  # link and reference are in Details. `names` is the integration name for each row's
  # delivery and `stage_names` the stage names by id. A reply with no action that Qory Apiary
  # has words for, and a failure that it has no words for, show no row.
  defp delivered_words(%{delivery: nil}, _assigns), do: nil
  defp delivered_words(%{delivery: :sent}, _assigns), do: {:text, sent_words()}

  defp delivered_words(%{delivery: {:delivered, reply}}, _assigns) do
    case action_words(reply.action) do
      nil -> nil
      action -> {:text, action}
    end
  end

  defp delivered_words(%{delivery: {:failed, reason, failure}} = row, assigns),
    do: failed_words(reason, failure, row, assigns)

  defp sent_words, do: gettext("Sent, waiting for the destination")

  defp failed_words(:invalid, %{member: member}, _row, assigns) when is_binary(member),
    do: invalid_words(member, assigns)

  defp failed_words(:invalid, %{member: nil, title_pointer: true}, _row, assigns),
    do: invalid_words(gettext("the ticket's title"), assigns)

  defp failed_words(:invalid, _failure, _row, assigns),
    do: invalid_words(gettext("the version"), assigns)

  defp failed_words(:refused, failure, _row, _assigns),
    do: cause_words(gettext("Not delivered: the destination refused it"), failure)

  defp failed_words(:unreachable, %{resending: true}, _row, _assigns),
    do: {:text, gettext("Not delivered yet")}

  defp failed_words(:unreachable, _failure, row, assigns) do
    {:text,
     gettext(
       "Not delivered. Check that %{integration} can reach the destination, then run %{stage} again. The destination did not answer.",
       integration: integration_words(row, assigns),
       stage: stage_words(row, assigns)
     )}
  end

  defp failed_words(:too_long, failure, _row, _assigns),
    do: cause_words(gettext("Not delivered: it is too long for the destination"), failure)

  defp failed_words(:target_gone, %{destination: destination}, _row, _assigns)
       when is_binary(destination) do
    {:text,
     gettext("Not delivered: %{target} no longer exists at the destination.",
       target: Apiary.ExternalText.line(destination)
     )}
  end

  defp failed_words(:not_permitted, %{destination: destination, resending: true}, row, assigns)
       when is_binary(destination) do
    integration = assigns.names[row.id] || row.system

    if is_binary(integration) do
      {:text,
       gettext("Not delivered yet. Give %{integration} write access to %{target}.",
         integration: Apiary.ExternalText.line(integration),
         target: Apiary.ExternalText.line(destination)
       )}
    end
  end

  defp failed_words(:not_permitted, %{destination: destination}, row, assigns)
       when is_binary(destination) do
    integration = assigns.names[row.id] || row.system
    stage = assigns.stage_names[row.stage_id]

    if is_binary(integration) and is_binary(stage) do
      {:text,
       gettext(
         "Not delivered: the integration may not write there. Give %{integration} write access to %{target}, then run %{stage} again.",
         integration: Apiary.ExternalText.line(integration),
         target: Apiary.ExternalText.line(destination),
         stage: stage
       )}
    end
  end

  defp failed_words(:target_removed, _failure, _row, _assigns),
    do: {:text, gettext("Not delivered: the destination was removed.")}

  defp failed_words(_reason, _failure, _row, _assigns), do: nil

  # An invalid version: where a second failure sends the reader depends on the harness that
  # holds the output type.
  defp invalid_words(member, %{qory: true}) do
    {:text,
     gettext(
       "Not delivered: %{member} does not meet the delivery rules. If it fails again, contact support.",
       member: member
     )}
  end

  defp invalid_words(member, _assigns) do
    {:text,
     gettext(
       "Not delivered: %{member} does not meet the delivery rules. If it fails again, ask whoever manages the workspace's harness to fix the output type.",
       member: member
     )}
  end

  # The cause, and under it the text the destination gave for it, where it gave one.
  defp cause_words(cause, %{detail: detail}) when is_binary(detail) do
    if String.trim(detail) == "", do: {:text, cause}, else: {:lines, cause, detail}
  end

  defp cause_words(cause, _failure), do: {:text, cause}

  # The integration and the stage of a failed delivery, in a sentence; "the integration" and
  # "the stage" where the page has no name for them.
  defp integration_words(row, assigns) do
    case assigns.names[row.id] || row.system do
      name when is_binary(name) -> Apiary.ExternalText.line(name)
      _none -> gettext("the integration")
    end
  end

  defp stage_words(row, assigns) do
    case assigns.stage_names[row.stage_id] do
      name when is_binary(name) -> name
      _none -> gettext("the stage")
    end
  end

  # What the adapter applied, for a delivery the destination answered; [] for any other.
  defp applied_of(%{delivery: {:delivered, %{applied: applied}}}), do: applied
  defp applied_of(_row), do: []

  defp action_words("created"), do: gettext("Created")
  defp action_words("updated"), do: gettext("Updated")
  defp action_words(_other), do: nil

  # The row's label: the attempt that stored the version, linked to its run's page where the
  # reader may read it. shortcut: the label is local to this component, as the attempt link
  # helper of the work item page is not built yet; replace it with that helper.
  defp run_words(%{attempt: attempt}) when is_integer(attempt),
    do: gettext("Attempt %{attempt}", attempt: Format.number(attempt))

  defp run_words(_row), do: gettext("An earlier attempt")

  # The stage and the time the run ended: "Build · Today, 14:30".
  defp when_words(row, stage_names, now) do
    at = at_words(row.at, now)

    case Map.get(stage_names, row.stage_id) do
      nil -> at
      stage -> "#{stage} · #{at}"
    end
  end

  defp at_words(at, now) do
    case Format.days_back(at, now) do
      0 -> gettext("Today, %{time}", time: Format.time(at))
      1 -> gettext("Yesterday, %{time}", time: Format.time(at))
      _other -> Format.datetime(at)
    end
  end

  defp base_words({:head, attempt}),
    do: gettext("Builds on: the head of attempt %{attempt}", attempt: Format.number(attempt))

  defp base_words(:start), do: gettext("Builds on: the starting point")
  defp base_words(:unknown), do: nil

  defp step_words({:change, id, nil}), do: Apiary.ExternalText.line(id)

  defp step_words({:change, id, change}),
    do: gettext("%{id} · %{change}", id: Apiary.ExternalText.line(id), change: external(change))

  defp step_words({:fix, finding}),
    do: gettext("Fix of review finding %{finding}", finding: Apiary.ExternalText.line(finding))

  defp step_words(nil), do: nil

  defp external(text), do: Apiary.ExternalText.sent(text) || ""
end

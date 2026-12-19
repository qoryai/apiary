defmodule ApiaryWeb.PolicyComponents do
  @moduledoc """
  The components of the security policy: the version pill and the version link, the mark
  of a rule, the source chip, the mode card, the rule form (and the composer with its
  reading line, kept for callers that have not moved to the form), the rules table with
  provenance, the suggestions of the harness, the history of changes
  with its diff, and the document well.

  The pages under `/:org/:workspace/policy` use all of them; the run page and the
  connections pages use the first four, so a version, a rule and where it came from look
  the same wherever a policy is named.

  Everything rendered here comes from `Apiary.Policy` or from a form: hosts, paths and
  names are only ever interpolated, never `raw/1`.
  """
  use Phoenix.Component
  use ApiaryWeb, :verified_routes
  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.CoreComponents,
    only: [
      avatar: 1,
      button: 1,
      filter_menu: 1,
      filter_tokens: 1,
      icon: 1,
      list_search: 1,
      menu_divider: 1,
      menu_heading: 1,
      menu_item: 1,
      notice: 1,
      row_menu: 1,
      sort_menu: 1,
      views: 1
    ]

  import ApiaryWeb.RichText

  # `RunComponents` uses the shared components of this module, so nothing of it is imported
  # here: its functions are called by their full name, which is no compile-time dependency.
  alias Apiary.Policy.Above
  alias ApiaryWeb.Format
  alias ApiaryWeb.PageComponents
  alias ApiaryWeb.PolicyLive.RuleList
  alias ApiaryWeb.RunComponents

  alias Phoenix.LiveView.JS

  ## Version pill and version link

  @doc """
  The version and digest, wherever a policy is named: page heads, history rows, the diff
  bar. `copy` adds the icon-only button that copies the full digest; `sm` is the 22 px
  pill of a history row, without shadow and without copy.
  """
  attr :id, :string, default: nil, doc: "required with `copy`: the copy button hangs on it"
  attr :version, :integer, default: nil, doc: "nil renders \"No version yet\""
  attr :digest, :string, default: nil, doc: "\"sha256=…\"; the first 12 hex characters show"
  attr :navigate, :string, default: nil, doc: "the version page"
  attr :copy, :boolean, default: false
  attr :size, :string, default: "md", values: ~w(sm md)

  attr :scope, :string,
    default: nil,
    doc:
      "whose version, when shown away from the version's page: \"workspace baseline\" or a system/path; a quiet suffix"

  attr :class, :any, default: nil

  def version_pill(%{version: nil} = assigns) do
    ~H"""
    <span id={@id} class={["q-vpill", @size == "sm" && "q-vpill-sm", @class]}>
      <span class="q-vpill-dg">{gettext("No version yet")}</span>
    </span>
    """
  end

  def version_pill(assigns) do
    ~H"""
    <span id={@id} class={["q-vpill", @size == "sm" && "q-vpill-sm", @class]} title={@digest}>
      <.link :if={@navigate} navigate={@navigate} class="q-vpill-v">
        <span class="sr-only">{gettext("Version")} </span>v{@version}
      </.link>
      <span :if={!@navigate} class="q-vpill-v"><span class="sr-only">{gettext("Version")} </span>v{@version}</span>
      <span :if={@digest} class="q-vpill-dg">
        <i :if={@size == "md"}>sha256</i>{short_digest(@digest)}
      </span>
      <span :if={@scope} class="q-vpill-scope"><span class="sr-only">{gettext("of")} </span>{@scope}</span>
      <button
        :if={@copy && @size == "md" && @digest && @id}
        id={"#{@id}-copy"}
        type="button"
        phx-hook="CopyToClipboard"
        data-copied-words={gettext("Copied")}
        data-copy={@digest}
        class="copy-btn q-vpill-copy tooltip tooltip-left"
        data-tip={gettext("Copy the digest")}
        aria-label={gettext("Copy the digest")}
      >
        <span class="copy-idle"><.icon name="hero-clipboard-document" class="size-3" /></span>
        <span class="copy-done"><.icon name="hero-check-micro" class="size-3" /></span>
        <span class="sr-only" aria-live="polite"></span>
      </button>
    </span>
    """
  end

  @doc """
  A version inside running text (a timeline head, a summary line, the run header): not a
  pill but a link, mono 600, underlined in the field line.
  """
  attr :version, :integer, required: true
  attr :navigate, :string, default: nil
  attr :title, :string, default: nil
  attr :class, :any, default: nil

  def version_link(%{navigate: nil} = assigns) do
    ~H"""
    <span class={["q-ver q-ver-plain", @class]} title={@title}>v{@version}</span>
    """
  end

  def version_link(assigns) do
    ~H"""
    <.link navigate={@navigate} class={["q-ver", @class]} title={@title}>v{@version}</.link>
    """
  end

  @doc "The first twelve hex characters of a `sha256=…` digest, as every page shows one."
  def short_digest("sha256=" <> hex), do: String.slice(hex, 0, 12)
  def short_digest(digest) when is_binary(digest), do: String.slice(digest, 0, 12)
  def short_digest(_digest), do: nil

  ## The mark of a rule

  @doc """
  The 18 px mark of a rule, in the vocabulary of a connection's decision mark: allow is
  the soft green check, deny the solid red barred circle, `pending` the dashed red outline
  of a host nothing has decided yet (a suggestion, a destination enforce would deny). In
  the table of rules deny is the soft red tile, so a column of them does not shout, and a
  rule not in force is a bare grey glyph.
  """
  attr :action, :string, required: true, values: ~w(allow deny pending)
  attr :class, :any, default: nil

  def rule_mark(assigns) do
    ~H"""
    <span class={["q-mark", rule_mark_class(@action), @class]} title={rule_mark_word(@action)}>
      <.icon
        name={if @action == "allow", do: "hero-check-micro", else: "hero-no-symbol-micro"}
        class="size-3"
      />
      <span class="sr-only">{rule_mark_word(@action)}</span>
    </span>
    """
  end

  defp rule_mark_class("allow"), do: "q-mark-ok"
  defp rule_mark_class("deny"), do: "q-mark-no"
  defp rule_mark_class("pending"), do: "q-mark-pend"

  defp rule_mark_word("allow"), do: gettext("Allow")
  defp rule_mark_word("deny"), do: gettext("Deny")
  defp rule_mark_word("pending"), do: gettext("Not allowed")

  ## Source chip

  @doc """
  Where a rule comes from: three shapes, three wordings, no status hue. `label` replaces
  the words where the same chip marks a change the workspace made ("workspace").
  """
  attr :source, :atom, required: true, values: [:workspace, :target, :workspace_locked]
  attr :label, :string, default: nil
  attr :class, :any, default: nil

  def source_chip(assigns) do
    ~H"""
    <span class={["q-src", source_class(@source), @class]}>
      <.icon :if={@source == :target} name="hero-book-open-micro" class="size-3" />
      <.icon :if={@source == :workspace_locked} name="hero-lock-closed-micro" class="size-3" />
      <svg
        :if={@source == :workspace}
        viewBox="0 0 16 16"
        class="size-3"
        fill="none"
        stroke="currentColor"
        stroke-width="1.6"
        stroke-linejoin="round"
        aria-hidden="true"
      >
        <path d="m8 2 5.2 3v6L8 14l-5.2-3V5z" />
      </svg>
      {@label || source_words(@source)}
    </span>
    """
  end

  defp source_class(:workspace), do: nil
  defp source_class(:target), do: "q-src-target"
  defp source_class(:workspace_locked), do: "q-src-lock"

  defp source_words(:workspace), do: gettext("Workspace")
  defp source_words(:target), do: gettext("This target")
  defp source_words(:workspace_locked), do: gettext("Workspace, locked")

  # A count beside a title, grouped as the reader's language groups it.
  defp count_label(n) when is_number(n), do: Format.number(n)
  defp count_label(other), do: other

  ## Section card

  @doc """
  A section card: a header with a title, a count and a trailing control, then whatever
  the section holds (a composer, a table), then a footer bar.
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :heading, :string, default: "h2", values: ~w(h2 h3), doc: "the title's heading level"
  attr :count, :any, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :trailing
  slot :description
  slot :inner_block, required: true
  slot :footer

  def sect(assigns) do
    ~H"""
    <section id={@id} class={["q-sect", @class]} aria-labelledby={"#{@id}-h"} {@rest}>
      <header>
        <.dynamic_tag tag_name={@heading} id={"#{@id}-h"}>{@title}</.dynamic_tag>
        <span :if={@count} id={"#{@id}-n"} class="q-sect-n">{count_label(@count)}</span>
        <span class="grow"></span>
        {render_slot(@trailing)}
        <p :if={@description != []}>{render_slot(@description)}</p>
      </header>
      {render_slot(@inner_block)}
      <footer :if={@footer != []}>{render_slot(@footer)}</footer>
    </section>
    """
  end

  ## Mode card

  @doc """
  The mode in force, a card above a policy page's tabs, the same on the workspace's Policy
  page (`level={:workspace}`) and on a target's Policy tab (`level={:target}`): a tile, the
  mode as the heading's value ("Mode: Enforce"), whose it is as a badge (the workspace's
  default; the target follows the workspace or overrides it; or the level above requires
  it), what it does and who follows it, and on the workspace's the record of the last 14
  days with the way to it.

  Change mode (`mode_open`) opens the choices in the card, never over the page, while
  `pick` is set: one option card per mode, each a native radio, the current one marked
  Current. Picking only selects (`mode_pick`); a pick that is not the mode now shows its
  question under the options, what it does (`effect`) and what follows (the inner block,
  such as what enforce would deny), and one button that names the pick and saves it
  (`mode_set`). Cancel, and Escape while the focus is in the choices (the `PolicyPage`
  hook), send `mode_cancel`. Nothing saves on a click.

  A reader who may not set a mode sees the card with no Change mode and the line that says
  who may; where the level above requires enforce (`floor`), the card says so and offers
  nothing.
  """
  attr :id, :string, default: "policy-mode"
  attr :level, :atom, required: true, values: [:workspace, :target]

  attr :scope, :map,
    required: true,
    doc: "the caller's scope: its organisation and workspace name the links"

  attr :mode, :string,
    required: true,
    values: ~w(observe enforce),
    doc: "the mode in force: the workspace's default, or the target's effective mode"

  attr :can_edit, :boolean,
    default: false,
    doc: "whether the reader may set the mode (`security_policy.set_mode`)"

  attr :floor, :any,
    default: nil,
    doc: "`%{name:}` where the level above the workspace requires enforce: nothing to change"

  attr :pick, :string,
    default: nil,
    doc: "the option picked while the choices are open; nil while they are shut"

  attr :versioned, :boolean,
    default: true,
    doc: "the workspace's: false while it has no policy version; the card then shows no mode"

  attr :following, :integer, default: 0, doc: "the workspace's: targets that follow the default"

  attr :own, :list,
    default: [],
    doc: "the workspace's: the modes of the targets that override it"

  attr :fact, :any,
    default: nil,
    doc:
      "the workspace's: :loading, nil, %{denied:, hosts:}, %{uncovered:, destinations:}, :covered (observe: runs reached out, every destination covered), :none_denied (enforce: runs reached out, none denied) or :none (no run reached out)"

  attr :setting, :string,
    default: "follow",
    values: ~w(follow observe enforce),
    doc: "the target's: follow the workspace, or override the workspace's mode"

  attr :workspace_default, :string,
    default: "observe",
    values: ~w(observe enforce),
    doc: "the target's: the workspace's default"

  attr :workspace, :string, default: nil, doc: "the target's: the workspace's name"
  attr :target, :string, default: nil, doc: "the target's: its name in its notation"

  attr :set, :any,
    default: nil,
    doc:
      "the target's: who overrode the mode, by address, and when, `%{by:, at:}`, or nil when unknown"

  slot :effect, doc: "the question's sentence: what the pick does, and in whose runs"
  slot :inner_block, doc: "what follows the question's sentence: what enforce would deny"

  def mode_card(assigns) do
    current = if assigns.level == :target, do: assigns.setting, else: assigns.mode
    floor = assigns.floor
    open? = assigns.pick != nil and assigns.can_edit and !floor
    options = mode_options(assigns)

    assigns =
      assign(assigns,
        current: current,
        shown: if(floor, do: "enforce", else: assigns.mode),
        open?: open?,
        options: options,
        picked: open? && Enum.find(options, &(&1.value == assigns.pick))
      )

    ~H"""
    <section
      id={@id}
      class="q-modecard"
      aria-labelledby={"#{@id}-h"}
      data-floor={@floor && "true"}
    >
      <div class="q-modecard-main">
        <span class="q-modecard-tile" aria-hidden="true">
          <%!-- With no policy version yet, the tile shows no mode's icon. --%>
          <.icon
            :if={@floor || @versioned}
            name={if @floor, do: "hero-lock-closed", else: mode_icon(@shown)}
            class="size-5"
          />
        </span>
        <div class="q-modecard-text">
          <div class="q-modecard-title">
            <h2 id={"#{@id}-h"} class="q-modecard-h">
              <span class="q-modecard-label">{gettext("Mode")}<span
                :if={@versioned}
                class="sr-only"
              >: </span></span>
              <span
                :if={@versioned}
                id={"#{@id}-value"}
                class="q-modecard-value"
              >{mode_name(@shown)}</span>
            </h2>
            <span :if={@floor} id={"#{@id}-required"} class="badge badge-sm">
              <.icon name="hero-lock-closed-micro" class="size-3" />{gettext("Required by %{name}",
                name: @floor.name
              )}
            </span>
            <span
              :if={!@floor && @level == :workspace && @versioned}
              id={"#{@id}-source"}
              class="badge badge-sm"
            >
              {gettext("Workspace default")}
            </span>
            <span
              :if={!@floor && @level == :target && @setting == "follow"}
              id={"#{@id}-source"}
              class="badge badge-sm"
            >
              <.icon name="hero-link-micro" class="size-3" />{gettext("Follows %{workspace}",
                workspace: @workspace
              )}
            </span>
            <span
              :if={!@floor && @level == :target && @setting != "follow"}
              id={"#{@id}-source"}
              class="badge badge-sm"
            >
              {gettext("Overridden")}
            </span>
          </div>
          <p id={"#{@id}-effect"} class="q-modecard-p">
            <%= cond do %>
              <% @floor && @level == :workspace -> %>
                {gettext("No workspace or target may observe: %{name} requires enforce.",
                  name: @floor.name
                )}
                <.rich text={floor_own_sentence(@scope, @own, @following)} />
              <% @floor -> %>
                <.rich text={floor_sentence(@setting, @set, @floor.name, reader(@scope))} />
              <% @level == :workspace -> %>
                <%!-- With no policy version yet, the card shows no mode. --%>
                {if @versioned, do: workspace_effect(@mode)}
                <.rich text={own_sentence(@scope, @own, @following)} />
              <% true -> %>
                <.rich text={
                  whose_sentence(@setting, @workspace_default, @workspace, @set, reader(@scope))
                } />
                {effect_sentence(@mode, @workspace)}
            <% end %>
            <span :if={!@floor && !@can_edit} id={"#{@id}-owners"}>
              {gettext("Only an owner or an admin sets a mode.")}
            </span>
          </p>
          <p
            :if={@level == :workspace && !@floor && @fact}
            id={"#{@id}-fact"}
            class="q-modecard-p"
          >
            <.mode_fact
              scope={@scope}
              fact={@fact}
              following={if @own != [], do: @following}
            />
          </p>
        </div>
        <.button
          :if={@can_edit && !@floor && !@open?}
          id={"#{@id}-change"}
          type="button"
          class="q-modecard-change"
          phx-click="mode_open"
          aria-controls={"#{@id}-form"}
          aria-expanded="false"
        >
          {gettext("Change mode")}
        </.button>
      </div>

      <form
        :if={@open?}
        id={"#{@id}-form"}
        class="q-modecard-form"
        phx-change="mode_pick"
        phx-submit="mode_set"
        novalidate
      >
        <fieldset>
          <legend id={"#{@id}-legend"} class="q-modecard-legend">
            {if @level == :workspace,
              do: gettext("Choose the workspace's default mode"),
              else: gettext("Choose the mode for %{target}", target: @target)}
          </legend>
          <div class="q-modeopts">
            <label :for={option <- @options} class="q-modeopt">
              <input
                id={"#{@id}-opt-#{option.value}"}
                type="radio"
                class="radio radio-sm radio-primary"
                name="mode"
                value={option.value}
                checked={@pick == option.value}
                aria-labelledby={"#{@id}-opt-#{option.value}-h"}
                aria-describedby={"#{@id}-opt-#{option.value}-p"}
              />
              <span id={"#{@id}-opt-#{option.value}-h"} class="q-modeopt-h">
                <.icon name={option.icon} class="size-5" />{option.label}
                <span
                  :if={option.value == @current && @versioned}
                  id={"#{@id}-current"}
                  class="badge badge-sm"
                >
                  {gettext("Current")}
                </span>
              </span>
              <span id={"#{@id}-opt-#{option.value}-p"} class="q-modeopt-p">{option.line}</span>
            </label>
          </div>
        </fieldset>

        <p :if={@pick == @current && @versioned} id={"#{@id}-now"} class="q-modecard-p">
          {gettext("%{mode} is the mode now.", mode: @picked.label)}
        </p>
        <div
          :if={@pick != @current}
          class="q-modeask"
          role="group"
          aria-labelledby={"#{@id}-q"}
          aria-describedby={@effect != [] && "#{@id}-q-effect"}
        >
          <h3 id={"#{@id}-q"} class="q-confirm-q">
            {mode_question(@level, @pick, @target, @workspace)}
          </h3>
          <p :if={@effect != []} id={"#{@id}-q-effect"} class="text-muted">
            {render_slot(@effect)}
          </p>
          {render_slot(@inner_block)}
        </div>

        <div class="q-modecard-act">
          <.button
            :if={@pick != @current}
            id={"#{@id}-set"}
            type="submit"
            variant="primary"
            aria-describedby={@effect != [] && "#{@id}-q-effect"}
            loading_text={gettext("Setting")}
          >
            {mode_submit(@level, @pick, @workspace)}
          </.button>
          <button id={"#{@id}-cancel"} type="button" class="btn btn-sm" phx-click="mode_cancel">
            {gettext("Cancel")}
          </button>
        </div>
      </form>
    </section>
    """
  end

  defp mode_icon("observe"), do: "hero-eye"
  defp mode_icon("follow"), do: "hero-link"
  defp mode_icon(_enforce), do: "hero-shield-exclamation"

  defp mode_name("observe"), do: gettext("Observe")
  defp mode_name(_enforce), do: gettext("Enforce")

  # The choices of the card, in their order: following the workspace first on a target.
  defp mode_options(%{level: level} = assigns) do
    own =
      for mode <- ~w(observe enforce),
          do: %{
            value: mode,
            label: mode_name(mode),
            icon: mode_icon(mode),
            line: workspace_effect(mode)
          }

    if level == :target do
      follow = %{
        value: "follow",
        label: gettext("Follow %{workspace}", workspace: assigns.workspace),
        icon: mode_icon("follow"),
        line:
          gettext("%{workspace}'s mode, now %{mode}. It changes when %{workspace}'s does.",
            workspace: assigns.workspace,
            mode: assigns.workspace_default
          )
      }

      [follow | own]
    else
      own
    end
  end

  defp mode_question(:workspace, "enforce", _target, _workspace),
    do: gettext("Set the workspace's default to enforce?")

  defp mode_question(:workspace, _observe, _target, _workspace),
    do: gettext("Set the workspace's default to observe?")

  defp mode_question(:target, "follow", target, workspace),
    do: gettext("Let %{target} follow %{workspace}?", target: target, workspace: workspace)

  defp mode_question(:target, "enforce", target, _workspace),
    do: gettext("Enforce %{target}?", target: target)

  defp mode_question(:target, _observe, target, _workspace),
    do: gettext("Observe %{target}?", target: target)

  defp mode_submit(:workspace, "enforce", _workspace), do: gettext("Set the default to enforce")
  defp mode_submit(:workspace, _observe, _workspace), do: gettext("Set the default to observe")

  defp mode_submit(:target, "follow", workspace),
    do: gettext("Follow %{workspace}", workspace: workspace)

  defp mode_submit(:target, "enforce", _workspace), do: gettext("Enforce this target")
  defp mode_submit(:target, _observe, _workspace), do: gettext("Observe this target")

  defp workspace_effect("observe"),
    do: gettext("What no rule names is let through and recorded; a deny rule holds.")

  defp workspace_effect(_enforce), do: gettext("A connection no rule allows is denied.")

  # Under a required mode, the targets that set observe for themselves are said to be
  # out of force, with the link to them.
  defp floor_own_sentence(scope, own, following) do
    case Enum.count(own, &(&1 == "observe")) do
      0 ->
        []

      n ->
        rich_gettext("%{own} is not in force.",
          own:
            {:link, ~p"/#{scope.organisation}/#{scope.workspace}/policy/targets?mode=own",
             ngettext(
               "The observe override of 1 of %{number} targets",
               "The observe override of %{n} of %{number} targets",
               n,
               n: Format.number(n),
               number: Format.number(following + length(own))
             )}
        )
    end
  end

  @doc """
  The line under a policy page's title where a level above the workspace holds
  (`Apiary.Policy.Above`): its tile and name, how many rules it has, whether it requires
  enforce and whether it allows only the hosts on its list, and the way to it where the edition
  gives one (`link`, `c:ApiaryWeb.Edition.above_policy_link/1`). Nothing without a level,
  and nothing for one that carries variables only (`policy: false`).
  """
  attr :id, :string, default: "policy-above"
  attr :above, :any, required: true, doc: "the `Apiary.Policy.Above`, or nil"
  attr :link, :any, default: nil, doc: "`%{path:, can_change:, new_rule_path:}` or nil"

  def above_line(%{above: nil} = assigns), do: ~H""
  def above_line(%{above: %Above{policy: false}} = assigns), do: ~H""

  def above_line(assigns) do
    assigns =
      assign(assigns,
        rules: Enum.count(assigns.above.rules, &(&1.kind == "host")),
        tile: String.first(assigns.above.name || "?")
      )

    ~H"""
    <p id={@id} class="q-above">
      <span class="q-tile" aria-hidden="true">{@tile}</span>
      <span>
        {pngettext(
          "plain",
          "%{name}'s policy applies here: %{number} rule",
          "%{name}'s policy applies here: %{number} rules",
          @rules,
          name: @above.name,
          number: Format.number(@rules)
        )}<span :if={@above.floor}>, {gettext("enforce required")}</span><span :if={
          !@above.own_allows
        }>, {gettext(
            "only hosts on its list allowed"
          )}</span>.
      </span>
      <.link :if={@link} id={"#{@id}-view"} navigate={@link.path} class="q-above-link">
        {gettext("View it")}
      </.link>
    </p>
    """
  end

  # Whether the targets follow the default: a whole sentence per case, the count a link to
  # the targets that set their own.
  # Who follows the workspace's mode, one sentence: every target, or how many of them, and
  # the ones that set their own, a link to them, with what they set.
  defp own_sentence(_scope, [], 0), do: []

  defp own_sentence(_scope, [], following),
    do: [
      ngettext("Its %{number} target follows it.", "All %{number} targets follow it.", following,
        number: Format.number(following)
      )
    ]

  defp own_sentence(scope, modes, following) do
    total = following + length(modes)

    rich_ngettext(
      "Followed by %{number} of %{total} target; %{own}.",
      "Followed by %{number} of %{total} targets; %{own}.",
      total,
      number: Format.number(following),
      total: Format.number(total),
      own:
        {:link, ~p"/#{scope.organisation}/#{scope.workspace}/policy/targets?mode=own",
         own_words(modes)}
    )
  end

  defp own_words([mode]) do
    if mode == "observe",
      do: gettext("1 overrides it with observe"),
      else: gettext("1 overrides it with enforce")
  end

  defp own_words(modes) do
    observe = Enum.count(modes, &(&1 == "observe"))
    enforce = length(modes) - observe
    number = Format.number(length(modes))

    cond do
      enforce == 0 ->
        gettext("%{number} override it with observe", number: number)

      observe == 0 ->
        gettext("%{number} override it with enforce", number: number)

      true ->
        gettext("%{number} override it: %{observe}, %{enforce}",
          number: number,
          observe:
            ngettext("%{number} observes", "%{number} observe", observe,
              number: Format.number(observe)
            ),
          enforce:
            ngettext("%{number} enforces", "%{number} enforce", enforce,
              number: Format.number(enforce)
            )
        )
    end
  end

  attr :fact, :any, required: true
  attr :following, :integer, default: nil, doc: "the targets that follow, when some do not"
  attr :scope, :map, required: true

  defp mode_fact(%{fact: :loading} = assigns) do
    ~H|<span class="skeleton q-skel inline-block w-64 align-middle"></span>|
  end

  defp mode_fact(%{fact: :none} = assigns) do
    ~H"""
    {gettext("No run has reached out in the last 14 days.")}
    """
  end

  defp mode_fact(%{fact: :covered} = assigns) do
    ~H"""
    {gettext(
      "Every destination that runs reached in the last 14 days is covered by a rule or allowed for every run."
    )}
    """
  end

  defp mode_fact(%{fact: :none_denied} = assigns) do
    ~H"""
    {gettext("No destination that runs reached in the last 14 days was denied.")}
    """
  end

  defp mode_fact(%{fact: %{denied: _}} = assigns) do
    ~H"""
    <.rich text={denied_sentence(@fact)} />
    <.link
      navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/network?decision=denied"}
      class="q-link"
    >
      {gettext("See them")}
    </.link>
    """
  end

  defp mode_fact(%{fact: %{uncovered: _}} = assigns) do
    ~H"""
    <.rich text={uncovered_sentence(@fact, @following)} />
    {gettext("Enforce would deny them.")}
    <.link
      navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/network"}
      class="q-link"
    >
      {gettext("See them")}
    </.link>
    """
  end

  defp denied_sentence(fact) do
    rich_gettext("In the last 14 days it denied %{attempts} to %{hosts}.",
      attempts: attempts(fact.denied),
      hosts:
        rich_ngettext("%{number} host", "%{number} hosts", fact.hosts,
          number: {:b, Format.number(fact.hosts)}
        )
    )
  end

  defp uncovered_sentence(fact, nil) do
    rich_gettext("In the last 14 days %{attempts} to %{destinations} had no rule.",
      attempts: attempts(fact.uncovered),
      destinations: destinations(fact.destinations)
    )
  end

  defp uncovered_sentence(fact, following) do
    rich_ngettext(
      "In the last 14 days %{attempts} to %{destinations} had no rule, in the %{number} target that follows it.",
      "In the last 14 days %{attempts} to %{destinations} had no rule, in the %{number} targets that follow it.",
      following,
      attempts: attempts(fact.uncovered),
      destinations: destinations(fact.destinations),
      number: Format.number(following)
    )
  end

  defp attempts(n),
    do:
      rich_ngettext("%{number} attempt", "%{number} attempts", n, number: {:b, Format.number(n)})

  defp destinations(n),
    do:
      rich_ngettext("%{number} destination", "%{number} destinations", n,
        number: {:b, Format.number(n)}
      )

  # Under a required mode: a target's own observe is kept and said to be out of force;
  # its own enforce, or following the workspace, is what holds anyway.
  defp floor_sentence("observe", %{by: by, at: %DateTime{} = at}, name, reader)
       when is_binary(by),
       do:
         rich_gettext(
           "Its observe override, set by %{by} %{when}, is not in force: %{name} requires enforce.",
           by: {:b, letter(by, reader)},
           when: when_words(at),
           name: name
         )

  defp floor_sentence("observe", _set, name, _reader),
    do: [gettext("Its observe override is not in force: %{name} requires enforce.", name: name)]

  defp floor_sentence(_setting, _set, name, _reader),
    do: [gettext("%{name} requires enforce in every workspace and target.", name: name)]

  # Whose the mode is: the workspace's, or the target's own with who set it and when; a
  # whole sentence per case, the workspace's mode a verb of its own.
  defp whose_sentence("follow", "enforce", workspace, _set, _reader),
    do: [gettext("It follows %{workspace}, which enforces.", workspace: workspace)]

  defp whose_sentence("follow", _observe, workspace, _set, _reader),
    do: [gettext("It follows %{workspace}, which observes.", workspace: workspace)]

  defp whose_sentence(_own, default, workspace, %{by: by, at: %DateTime{} = at}, reader)
       when is_binary(by) do
    if default == "enforce",
      do:
        rich_gettext("Overridden by %{by} %{when}; %{workspace} enforces.",
          by: {:b, letter(by, reader)},
          when: when_words(at),
          workspace: workspace
        ),
      else:
        rich_gettext("Overridden by %{by} %{when}; %{workspace} observes.",
          by: {:b, letter(by, reader)},
          when: when_words(at),
          workspace: workspace
        )
  end

  defp whose_sentence(_own, "enforce", workspace, _set, _reader),
    do: [gettext("Overridden; %{workspace} enforces.", workspace: workspace)]

  defp whose_sentence(_own, _observe, workspace, _set, _reader),
    do: [gettext("Overridden; %{workspace} observes.", workspace: workspace)]

  # A person in a sentence: their first letter, with the address as its tooltip
  # (`ApiaryWeb.CoreComponents.avatar/1`).
  defp letter(email, reader) do
    assigns = %{email: email, reader: reader}
    ~H|<.avatar email={@email} reader={@reader} size="xs" />|
  end

  defp reader(%{user: %{email: email}}), do: email
  defp reader(_scope), do: nil

  defp when_words(at) do
    case Format.days_back(at, DateTime.utc_now()) do
      0 -> gettext("today")
      1 -> gettext("yesterday")
      _ -> gettext("on %{date}", date: Format.day(at))
    end
  end

  defp effect_sentence("observe", workspace),
    do:
      gettext(
        "What no rule names is let through and recorded; a deny rule holds, and so do %{workspace}'s locked rules.",
        workspace: workspace
      )

  defp effect_sentence(_enforce, _workspace),
    do: gettext("A connection no rule allows is denied.")

  ## Rule composer

  @doc """
  The composer of a host rule: a line over the list of rules, opened by Add rule, never a
  modal. The reading line under the fields reads the rule back; the button is off until
  the reading is `:ok` or `:note`. Cancel sends `composer_close`.

  Kept for callers that have not moved to the rule form's pages (`rule_form/1`, and
  `rule_list/1`'s `add_path`): the core's pages use those. It goes once no caller is left.
  """
  attr :id, :string, required: true
  attr :form, :any, required: true, doc: "action, host, paths, every"
  attr :scope, :atom, required: true, values: [:workspace, :target]
  attr :reading, :map, default: nil
  attr :queued, :integer, default: 0, doc: "pasted hosts still to add"
  attr :class, :any, default: nil

  attr :host_placeholder, :string,
    default: nil,
    doc: "nil says \"api.example or *.internal.example\""

  def rule_composer(assigns) do
    reading =
      assigns.reading || %{kind: :hint, text: [], fix: nil, acts: [], invalid: [], button: nil}

    deny? = assigns.form[:action].value == "deny"

    assigns =
      assigns
      |> assign(:reading, reading)
      |> assign(:deny?, deny?)
      |> assign(:every?, assigns.form[:every].value == "true")
      |> assign(:ready?, reading.kind in [:ok, :note])

    ~H"""
    <.form
      for={@form}
      id={@id}
      class={["q-composer", @class]}
      aria-label={
        if @scope == :workspace,
          do: gettext("Add a host rule"),
          else: gettext("Add a rule for this target")
      }
      phx-change="composer_change"
      phx-submit="composer_save"
      phx-hook="RuleComposer"
      autocomplete="off"
      novalidate
    >
      <input type="hidden" name={@form[:action].name} value={@form[:action].value} />
      <input type="hidden" name={@form[:every].name} value={@form[:every].value} />
      <div class="q-seg q-composer-seg" role="group" aria-label={gettext("Action")}>
        <button
          type="button"
          aria-pressed={to_string(!@deny?)}
          phx-click={JS.push("composer_action", value: %{action: "allow"})}
        >
          {gettext("Allow")}
        </button>
        <button
          type="button"
          class="q-seg-deny"
          aria-pressed={to_string(@deny?)}
          phx-click={JS.push("composer_action", value: %{action: "deny"})}
        >
          {gettext("Deny")}
        </button>
      </div>
      <label>
        <span class="sr-only">{gettext("Host")}</span>
        <input
          type="text"
          id={"#{@id}-host"}
          name={@form[:host].name}
          value={@form[:host].value}
          class="q-input q-input-m"
          placeholder={@host_placeholder || gettext("api.example or *.internal.example")}
          spellcheck="false"
          autocomplete="off"
          autocapitalize="off"
          autocorrect="off"
          maxlength="300"
          phx-debounce="150"
          aria-invalid={:host in @reading.invalid && "true"}
          aria-describedby={"#{@id}-reads"}
        />
      </label>
      <label>
        <span class="sr-only">{gettext("Paths, optional")}</span>
        <input
          type="text"
          id={"#{@id}-paths"}
          name={@form[:paths].name}
          value={if @deny?, do: "", else: @form[:paths].value}
          class="q-input q-input-m"
          placeholder={
            cond do
              @deny? -> gettext("A deny is of the whole host")
              @every? -> gettext("Every path")
              true -> gettext("Every path, or /v1/* /health")
            end
          }
          spellcheck="false"
          autocomplete="off"
          autocapitalize="off"
          autocorrect="off"
          maxlength="4000"
          phx-debounce="150"
          disabled={@deny?}
          aria-invalid={:paths in @reading.invalid && "true"}
          aria-describedby={"#{@id}-reads"}
        />
      </label>
      <span class="q-composer-go">
        <.button id={"#{@id}-cancel"} type="button" phx-click="composer_close">
          {gettext("Cancel")}
        </.button>
        <.button type="submit" variant="primary" id={"#{@id}-add"} disabled={!@ready?}>
          {@reading.button ||
            if(@scope == :workspace, do: gettext("Add rule"), else: gettext("Add for this target"))}
        </.button>
      </span>
      <.reading_line id={"#{@id}-reads"} reading={@reading} queued={@queued} />
    </.form>
    """
  end

  attr :id, :string, required: true
  attr :reading, :map, required: true
  attr :queued, :integer, default: 0

  defp reading_line(%{reading: %{kind: :refusal}} = assigns) do
    ~H"""
    <div id={@id} class="q-refusal" role="alert">
      <.notice kind={:error}>
        <.rich text={@reading.text} />
        <span :if={@reading.acts != []} class="q-notice-acts">
          <.reading_act :for={act <- @reading.acts} act={act} />
        </span>
      </.notice>
    </div>
    """
  end

  defp reading_line(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "q-reads",
        @reading.kind == :ok && "q-reads-ok",
        @reading.kind == :error && "q-reads-bad"
      ]}
      role={if @reading.kind == :error, do: "alert", else: "status"}
    >
      <.icon name={reading_icon(@reading.kind)} class="size-3.5" />
      <span>
        <.rich text={@reading.text} />
        <.reading_act :if={@reading.fix} act={@reading.fix} />
        <span :if={@queued > 0} id={"#{@id}-queued"} class="q-reads-queued">
          {ngettext("%{number} more to add", "%{number} more to add", @queued,
            number: Format.number(@queued)
          )}
        </span>
      </span>
    </div>
    """
  end

  attr :act, :any, required: true

  defp reading_act(%{act: {label, event, values}} = assigns) do
    assigns = assign(assigns, label: label, event: event, values: values)

    ~H"""
    <button type="button" class="q-link q-reads-fix" phx-click={JS.push(@event, value: @values)}>
      {@label}
    </button>
    """
  end

  defp reading_icon(:ok), do: "hero-check-micro"
  defp reading_icon(:error), do: "hero-exclamation-triangle-micro"
  defp reading_icon(_hint_or_note), do: "hero-information-circle-micro"

  ## Rule form

  @doc """
  The form of a host rule, a separate page (`ApiaryWeb.PageComponents.page_form/1`):
  the New rule page, `…/policy/rules/new` of the workspace or of a target, and the Edit
  rule page, `…/policy/rules/:id/edit`; an edition draws it too for a level above the
  workspace (`scope` `:organisation`). Top to bottom: the title and its sentence (the
  `description` slot), "What should runs do?" as two radio cards, Allow and Deny, each
  saying what it does; Host, a labelled field with its help under it (on Edit, the host
  shown and kept); Paths, optional, for an allow only (a deny says it covers every path);
  "What this rule does", the rule read back in plain words as it is typed
  (`ApiaryWeb.PolicyLive.Reading`); then the foot, the button and Cancel back to the list
  as it was left (`cancel`), and when the rule takes effect.

  An error is said under the field it is about, with its repair as a link, and marks the
  field (`aria-invalid`, `aria-describedby`); a refusal, the reading's or the domain's
  (`error`, until the form is edited again), stands in the reading's place, above the
  foot. The button is never off: the page answers a press with what is wrong and the
  focus on the first field it names.

  The events are the page's (`ApiaryWeb.PolicyLive.Common`): `rule_validate` on a change,
  `rule_save` on the button, `rule_paste` when a list of hosts is pasted into Host (the
  first fills the field, the rest are counted beside its label, `queued`), and the
  reading's links, `rule_use`, `rule_every`, `show_rule` and `open_workspace_rule`.
  """
  attr :id, :string, required: true, doc: "the page's; the fields' ids start with it"
  attr :title, :string, required: true
  attr :form, :any, required: true, doc: "action, host, paths, every"

  attr :scope, :atom,
    required: true,
    values: [:workspace, :target, :organisation],
    doc: "where the rule is written: the workspace, a target, or a level above the workspace"

  attr :reading, :map, default: nil
  attr :queued, :integer, default: 0, doc: "pasted hosts still to add"
  attr :cancel, :string, required: true, doc: "the list as the reader left it"
  attr :cancel_by, :string, default: "patch", values: ~w(patch navigate)

  attr :editing, :string,
    default: nil,
    doc: "the host of the rule edited: shown, never a field; nil on New rule"

  attr :error, :string, default: nil, doc: "the domain's refusal of the last save"

  attr :error_field, :atom,
    default: nil,
    doc: "`:host` draws `error` under the Host field; nil draws it above Save"

  attr :host_placeholder, :string,
    default: nil,
    doc: "nil says \"api.example.com\""

  # Whether the form draws its Paths row, on Allow and on Deny: the page passes whether the
  # instance has `path_rules` (`Apiary.Features.on?/1`), as a component does not ask
  # `Apiary.Features` (docs/ui.md); a caller that does not pass it keeps the row. Without
  # the row the form still carries the rule's paths: Edit fills them, and its save writes
  # them unchanged.
  attr :paths, :boolean, default: true

  slot :description, doc: "one sentence: what the page is for, and where the rule applies"

  def rule_form(assigns) do
    reading = assigns.reading || ApiaryWeb.PolicyLive.Reading.hint()
    deny? = assigns.form[:action].value == "deny"
    errors = Map.new(reading.errors, fn {field, text, fix} -> {field, {text, fix}} end)

    assigns =
      assign(assigns,
        reading: reading,
        deny?: deny?,
        host_error: errors[:host],
        paths_error: errors[:paths],
        refusal?: reading.kind == :refusal,
        button:
          reading.button ||
            if(assigns.scope == :target,
              do: gettext("Add target rule"),
              else: gettext("Add rule")
            )
      )

    ~H"""
    <PageComponents.page_form id={@id} title={@title}>
      <:description :if={@description != []}>{render_slot(@description)}</:description>
      <.form
        for={@form}
        id={"#{@id}-form"}
        class="q-rule-form"
        phx-change="rule_validate"
        phx-submit="rule_save"
        phx-hook="RuleComposer"
        data-paste="rule_paste"
        autocomplete="off"
        novalidate
      >
        <input type="hidden" name={@form[:every].name} value={@form[:every].value} />
        <fieldset class="q-choices">
          <legend id={"#{@id}-action-legend"} class="q-choices-legend">
            {gettext("What should runs do?")}
          </legend>
          <div class="q-choice-row">
            <label :for={action <- ~w(allow deny)} class="q-choice">
              <input
                id={"#{@id}-#{action}"}
                type="radio"
                class="radio radio-sm radio-primary"
                name={@form[:action].name}
                value={action}
                checked={if action == "deny", do: @deny?, else: !@deny?}
                aria-describedby={"#{@id}-#{action}-p"}
              />
              <span class="q-choice-h">
                <span
                  class={["q-mark", if(action == "deny", do: "q-mark-no", else: "q-mark-ok")]}
                  aria-hidden="true"
                >
                  <.icon
                    name={if action == "deny", do: "hero-no-symbol-micro", else: "hero-check-micro"}
                    class="size-3"
                  />
                </span>
                {if action == "deny", do: gettext("Deny"), else: gettext("Allow")}
              </span>
              <span id={"#{@id}-#{action}-p"} class="q-choice-p">
                {if action == "deny",
                  do: gettext("Runs may not connect to the host, in observe and in enforce."),
                  else:
                    gettext(
                      "Runs may connect to the host. Needed under enforce, where a host no rule allows is denied."
                    )}
              </span>
            </label>
          </div>
        </fieldset>

        <div :if={@editing} class="q-rule-field">
          <span class="q-rule-label">{gettext("Host")}</span>
          <span id={"#{@id}-host-shown"} class="q-rule-shown">{@editing}</span>
        </div>
        <div :if={!@editing} class="q-rule-field">
          <label for={"#{@id}-host"} class="q-rule-label">
            {gettext("Host")}
            <span :if={@queued > 0} id={"#{@id}-queued"} class="q-reads-queued">
              {ngettext("%{number} more to add", "%{number} more to add", @queued,
                number: Format.number(@queued)
              )}
            </span>
          </label>
          <input
            type="text"
            id={"#{@id}-host"}
            name={@form[:host].name}
            value={@form[:host].value}
            class={["input q-rule-input", @host_error && "input-error"]}
            placeholder={@host_placeholder || gettext("api.example.com")}
            spellcheck="false"
            autocomplete="off"
            autocapitalize="off"
            autocorrect="off"
            maxlength="300"
            phx-debounce="150"
            aria-invalid={(@host_error || (@refusal? && :host in @reading.invalid)) && "true"}
            aria-describedby={if @host_error, do: "#{@id}-host-error", else: "#{@id}-host-hint"}
          />
          <p :if={!@host_error} id={"#{@id}-host-hint"} class="q-rule-hint">
            <.rich text={ApiaryWeb.PolicyLive.Reading.host_hint()} />
          </p>
          <.rule_field_error :if={@host_error} id={"#{@id}-host-error"} error={@host_error} />
          <.notice :if={@error && @error_field == :host} kind={:error}>
            <span id={"#{@id}-write-error"} role="alert">{@error}</span>
          </.notice>
        </div>

        <%!-- The Paths row, drawn only with `paths`. Paths, optional, for an allow: left
             empty, every path is allowed; separate paths with spaces, and end one with `*`
             for everything below it, such as `/v1/*`. A deny covers every path of the host.
             Host and Paths are each labelled with their help under them (a deny takes no
             paths and says so); a path's error has the repair Every path. A target's
             suggestion's Allow with paths… opens New rule with the host filled and the
             focus in Paths (`?host=…&focus=paths`; `?action=deny` picks Deny). --%>
        <div :if={@paths && @deny?} class="q-rule-field">
          <span class="q-rule-label">{gettext("Paths")}</span>
          <p id={"#{@id}-paths-deny"} class="q-rule-hint">
            {gettext("A deny covers every path of the host.")}
          </p>
        </div>
        <div :if={@paths && !@deny?} class="q-rule-field">
          <label for={"#{@id}-paths"} class="q-rule-label">
            {gettext("Paths")}<span class="q-rule-opt">{gettext("Optional")}</span>
          </label>
          <input
            type="text"
            id={"#{@id}-paths"}
            name={@form[:paths].name}
            value={@form[:paths].value}
            class={["input q-rule-input", @paths_error && "input-error"]}
            placeholder={gettext("Every path")}
            spellcheck="false"
            autocomplete="off"
            autocapitalize="off"
            autocorrect="off"
            maxlength="4000"
            phx-debounce="150"
            aria-invalid={@paths_error && "true"}
            aria-describedby={if @paths_error, do: "#{@id}-paths-error", else: "#{@id}-paths-hint"}
          />
          <p :if={!@paths_error} id={"#{@id}-paths-hint"} class="q-rule-hint">
            <.rich text={ApiaryWeb.PolicyLive.Reading.paths_hint()} />
          </p>
          <.rule_field_error :if={@paths_error} id={"#{@id}-paths-error"} error={@paths_error} />
        </div>

        <%!-- Polite, and keyed by the kind of reading: a new kind is announced, a reading
             that only follows the typing is not. --%>
        <div
          :if={!@refusal? && !@error && @reading.preview}
          id={"#{@id}-preview"}
          class={["q-rule-preview", "q-rule-preview-#{elem(@reading.preview, 0)}"]}
          aria-live="polite"
          aria-relevant="additions"
        >
          <h2 class="q-rule-preview-h">{gettext("What this rule does")}</h2>
          <p
            :if={elem(@reading.preview, 0) != :refusal}
            id={"#{@id}-preview-#{elem(@reading.preview, 0)}"}
            class="q-reads"
          >
            <.icon name={preview_icon(elem(@reading.preview, 0))} class="size-3.5" />
            <span id={"#{@id}-reads"}><.rich text={elem(@reading.preview, 1)} /></span>
          </p>
          <%!-- What the save refuses, as the form shows a refusal. --%>
          <.notice :if={elem(@reading.preview, 0) == :refusal} kind={:error}>
            <span id={"#{@id}-preview-refusal"}><.rich text={elem(@reading.preview, 1)} /></span>
          </.notice>
        </div>
        <div :if={@refusal?} id={"#{@id}-refusal"} class="q-refusal" role="alert">
          <.notice kind={:error}>
            <.rich text={@reading.text} />
            <span :if={@reading.acts != []} class="q-notice-acts">
              <.reading_act :for={act <- @reading.acts} act={act} />
            </span>
          </.notice>
        </div>
        <.notice :if={@error && @error_field != :host} kind={:error}>
          <span id={"#{@id}-write-error"} role="alert">{@error}</span>
        </.notice>

        <PageComponents.page_form_foot id={"#{@id}-save"} cancel={@cancel} cancel_by={@cancel_by}>
          <.button type="submit" variant="primary" id={"#{@id}-add"}>{@button}</.button>
          <:note>{gettext("It takes effect within a heartbeat, about 30 s.")}</:note>
        </PageComponents.page_form_foot>
      </.form>
    </PageComponents.page_form>
    """
  end

  attr :id, :string, required: true
  attr :error, :any, required: true, doc: "`{text, fix}`"

  # An error under its field: the reading's sentence, then its repair as a link.
  defp rule_field_error(assigns) do
    assigns = assign(assigns, text: elem(assigns.error, 0), fix: elem(assigns.error, 1))

    ~H"""
    <p id={@id} class="q-rule-error">
      <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
      <span><.rich text={@text} /><.reading_act :if={@fix} act={@fix} /></span>
    </p>
    """
  end

  defp preview_icon(:ok), do: "hero-check-micro"
  defp preview_icon(_idle_or_note), do: "hero-information-circle-micro"

  ## The list of rules

  @doc """
  A list of host rules on the list pattern (docs/ui.md, Lists), the Network access section
  of the workspace's policy page and of a target's Policy tab: with `title`, the section's
  header (the heading, how many rules (`count`), the `link` slot and Add rule) and its line (the
  `description` slot); the views with their counts, the search with the Filter menu and
  Sort, the filters in force as tokens and how many rules match, one line a rule
  (`rule_line/1`) and the pages. The query is `ApiaryWeb.PolicyLive.RuleList`'s, and every
  control is a patch of the URL `path` gives a query; the search sends `rules_search`.

  Add rule is the section's one primary button, a link to the New rule page (`add_path`,
  nil for a reader who may not add one); a row's Edit leads to its Edit rule page
  (`edit_path`). Without `add_path`, a caller that has not moved to those pages still gets
  Add rule in the search's bar (`can_add`, `adding`), opening the composer of its
  `composer` slot under the filters, and the rows' Edit paths (`edit_paths`); both go once
  no caller is left.

  `listing` is what `ApiaryWeb.PolicyLive.RuleList.list/3` answered; `activity` is
  `:loading`, `:unavailable` (the use is not shown, never faked) or the map of
  `Apiary.Policy.rule_activity/3`.
  """
  attr :id, :string, required: true, doc: "the table's region; the controls' ids start with it"
  attr :label, :string, required: true, doc: "the table's accessible name"
  attr :listing, :map, required: true
  attr :query, :any, required: true
  attr :path, :any, required: true, doc: "the URL of a query"
  attr :sections, :list, required: true, doc: "the Filter menu's, `RuleList.sections/2`"
  attr :default_sort, :string, required: true, doc: "the list's default order, in words"
  attr :activity, :any, default: :unavailable
  attr :source, :boolean, default: false, doc: "show where each rule is written"
  attr :title, :string, default: nil, doc: "the section's heading: with it, its header"
  attr :heading_id, :string, default: nil, doc: "the heading's id; `<id>-h` by default"
  attr :count, :integer, default: nil, doc: "with `title`: how many rules, beside it"

  attr :add_path, :string,
    default: nil,
    doc: "the New rule page: Add rule shows, the section's primary button; nil for a reader"

  attr :edit_path, :any,
    default: nil,
    doc: "a rule's id to its Edit rule page: the rows' Edit; nil keeps Edit paths"

  attr :can_add, :boolean,
    default: false,
    doc:
      "without `add_path`: Add rule in the bar opens the composer (kept until no caller is left)"

  attr :adding, :boolean, default: false, doc: "without `add_path`: the composer is open"
  attr :can_lock, :boolean, default: false
  attr :fresh, :any, default: %{}, doc: "%{rule id => version}: new in the version in force"
  attr :ruled_host, :string, default: nil, doc: "the host `?rule=` points at"
  attr :empty, :string, default: nil, doc: "the line of a list with no rule at all"

  attr :views, :list,
    default: [:all, :allow, :deny, :locked],
    doc: "the views shown, of `:all`, `:allow`, `:deny` and `:locked`"

  attr :use_label, :string, default: nil, doc: "the use column's heading; the last 14 days"

  attr :confirming, :any,
    default: nil,
    doc: "the id of the rule whose row asks to confirm an act on it (`confirm` slot)"

  slot :link, doc: "with `title`: the header's link, such as what the runs reached"
  slot :description, doc: "with `title`: the section's line under its header"
  slot :composer, doc: "without `add_path`: the composer, under the filters"

  slot :confirm,
    doc: "what the row `confirming` names shows in place of its cells: an `inline_confirm/1`"

  def rule_list(assigns) do
    listing = assigns.listing

    assigns =
      assign(assigns,
        seen?: is_map(assigns.activity),
        off?: Enum.any?(listing.rows, & &1.off),
        used?: assigns.activity != :unavailable,
        use_label: assigns.use_label || gettext("Last 14 days"),
        heading_id: assigns.heading_id || "#{assigns.id}-h"
      )

    ~H"""
    <div :if={@title || @add_path} id={"#{@id}-head"} class="q-psec-h q-rules-h">
      <h2 :if={@title} id={@heading_id}>{@title}</h2>
      <span :if={@title && @count} id={"#{@id}-count"} class="q-psec-n">
        {ngettext("%{number} rule", "%{number} rules", @count, number: Format.number(@count))}
      </span>
      <span class="grow"></span>
      {render_slot(@link)}
      <.button :if={@add_path} id={"#{@id}-add"} variant="primary" patch={@add_path}>
        <.icon name="hero-plus-micro" class="size-4" />{gettext("Add rule")}
      </.button>
    </div>
    <p :if={@title && @description != []} id={"#{@id}-line"} class="q-psec-p">
      {render_slot(@description)}
    </p>

    <.views id={"#{@id}-views"} label={gettext("Views")}>
      <:view
        :for={{view, word, label, count} <- rule_views(@listing.counts, @views)}
        id={"#{@id}-view-#{word}"}
        patch={@path.(%{@query | view: view, page: 1})}
        current={@query.view == view}
        count={Format.number(count)}
      >
        {label}
      </:view>
    </.views>

    <div id={"#{@id}-bar"} class="q-bar q-pr-bar">
      <.list_search
        id={"#{@id}-query"}
        class="q-find-query"
        label={gettext("Find a host")}
        placeholder={gettext("Find a host, e.g. *.github.example seen:no")}
        value={@query.text}
        change="rules_search"
      />
      <.filter_menu id={"#{@id}-filter"} count={length(@query.tokens)}>
        <%= for section <- @sections do %>
          <.menu_heading title={section.title} />
          <.menu_item
            :for={{item, n} <- Enum.with_index(section.items)}
            id={"#{@id}-filter-#{section.key}-#{n}"}
            patch={@path.(RuleList.toggle(@query, item.token))}
            checked={item.token in @query.tokens}
            hint={
              ngettext("%{number} rule", "%{number} rules", item.count,
                number: Format.number(item.count)
              )
            }
          >
            <span class={section.key == "by" && "font-mono"}>{item.label}</span>
          </.menu_item>
        <% end %>
      </.filter_menu>
      <.sort_menu id={"#{@id}-sort"} current={sort_words(@query.sort, @default_sort)}>
        <.menu_item
          :for={sort <- RuleList.sorts()}
          :if={sort != :used or @used?}
          id={"#{@id}-sort-#{sort}"}
          patch={@path.(%{@query | sort: sort, page: 1})}
          checked={@query.sort == sort}
        >
          {sort_words(sort, @default_sort)}
        </.menu_item>
      </.sort_menu>
      <.button
        :if={@can_add && !@add_path}
        id={"#{@id}-add"}
        phx-click="composer_open"
        aria-expanded={to_string(@adding)}
      >
        <.icon name="hero-plus-micro" class="size-4 text-faint" />{gettext("Add rule")}
      </.button>
    </div>

    <.filter_tokens
      id={"#{@id}-tokens"}
      clear={RuleList.narrowed?(@query) && @path.(RuleList.clear(@query))}
    >
      <:token
        :for={token <- @query.tokens}
        id={"#{@id}-token-#{elem(token, 0)}"}
        class="q-tok-q"
        patch={@path.(RuleList.toggle(@query, token))}
        label={gettext("Remove %{token}", token: RuleList.token_text(token))}
      >
        <span class="q-tok-k">{token_key(token)}:</span>{token_value(token)}
      </:token>
    </.filter_tokens>

    {if !@add_path, do: render_slot(@composer)}

    <%!-- Always there, so a screen reader hears what a view or the search left. --%>
    <div id={"#{@id}-status"} role="status" class="q-status">
      <p :if={@listing.match && !@listing.loading} id={"#{@id}-summary"} class="q-matchline">
        <.rich text={
          rich_ngettext("%{number} rule matches", "%{number} rules match", @listing.match,
            number: {:b, Format.number(@listing.match)}
          )
        } />
        <.link
          :if={@query.tokens == []}
          id={"#{@id}-clear"}
          patch={@path.(RuleList.clear(@query))}
          class="q-tok-clear"
        >
          {gettext("Clear")}
        </.link>
        <span :if={@listing.unseen} id={"#{@id}-unseen"}>
          {gettext("The use of the last 14 days could not be counted, so seen: narrows nothing.")}
        </span>
      </p>
      <p
        :if={
          !@listing.loading && @listing.rows == [] &&
            (RuleList.narrowed?(@query) or @query.view != :all)
        }
        class="sr-only"
      >
        {gettext("No rule matches.")}
      </p>
      <p
        :if={!@listing.loading && !@listing.match && @listing.rows != [] && @query.view != :all}
        class="sr-only"
      >
        {ngettext("%{number} rule matches", "%{number} rules match", @listing.total,
          number: Format.number(@listing.total)
        )}
      </p>
    </div>

    <div
      id={@id}
      class="q-tbl q-pr-wrap overflow-x-auto rounded-box border border-line bg-base-100 shadow-xs"
      tabindex="0"
      role="region"
      aria-label={@label}
      aria-busy={@listing.loading && "true"}
    >
      <table class="table q-pr">
        <thead>
          <tr>
            <th scope="col" class="q-pr-mk">
              <span class="sr-only">{gettext("Allow or deny")}</span>
            </th>
            <th scope="col">{gettext("Host")}</th>
            <th scope="col">{gettext("Paths")}</th>
            <th :if={@source} scope="col" class="q-from-sm">{gettext("Source")}</th>
            <th :if={@seen? or @off?} scope="col" class="q-from-sm">{@use_label}</th>
            <th scope="col" class="q-from-md">{gettext("Added")}</th>
            <th scope="col" class="q-pr-acts"><span class="sr-only">{gettext("Actions")}</span></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={n <- if(@listing.loading, do: 1..6, else: [])}>
            <td class="q-pr-mk"></td>
            <td>
              <span class={["skeleton q-skel", if(rem(n, 2) == 0, do: "w-44", else: "w-36")]}></span>
            </td>
            <td><span class="skeleton q-skel w-16"></span></td>
            <td :if={@source} class="q-from-sm"><span class="skeleton q-skel w-20"></span></td>
            <td :if={@seen? or @off?} class="q-from-sm">
              <span class="skeleton q-skel w-16"></span>
            </td>
            <td class="q-from-md"><span class="skeleton q-skel w-24"></span></td>
            <td class="q-pr-acts"></td>
          </tr>
          <tr :if={!@listing.loading && @listing.rows == []}>
            <td colspan="7" class="q-pr-none">
              {if RuleList.narrowed?(@query) or @query.view != :all or !@empty,
                do: gettext("No rule matches."),
                else: @empty}
            </td>
          </tr>
          <%= for row <- @listing.rows do %>
            <tr
              :if={@confirming != nil && @confirming == row.id}
              id={"rule-#{row.id}"}
              class="q-pr-row q-confirming"
            >
              <td colspan="7" class="q-confirm-cell">
                <div class="q-confirm-view">{render_slot(@confirm, row)}</div>
              </td>
            </tr>
            <.rule_line
              :if={@confirming == nil || @confirming != row.id}
              id={"rule-#{row.id}"}
              rule={row}
              source={@source}
              use?={@seen? or @off?}
              seen={@seen? && seen_of(@activity, row)}
              can_lock={@can_lock}
              fresh={Map.get(@fresh, row.id)}
              ruled={@ruled_host != nil && @ruled_host == row.host}
              edit_path={@edit_path && @edit_path.(row.id)}
            />
          <% end %>
        </tbody>
      </table>
    </div>

    <RunComponents.pager
      :if={!@listing.loading && @listing.total > 0}
      id={"#{@id}-pages"}
      prefix={"#{@id}-pages"}
      first={@listing.first}
      last={@listing.last}
      total={@listing.total}
      previous={@listing.page > 1 && @path.(%{@query | page: @listing.page - 1})}
      next={@listing.page < @listing.pages && @path.(%{@query | page: @listing.page + 1})}
      previous_label={gettext("Previous")}
      next_label={gettext("Next")}
    />
    """
  end

  # The views, each with the word the URL writes it with, those the list shows.
  defp rule_views(counts, views) do
    Enum.filter(
      [
        {:all, "all", gettext("All"), counts.all},
        {:allow, "allowed", gettext("Allowed"), counts.allow},
        {:deny, "denied", gettext("Denied"), counts.deny},
        {:locked, "locked", gettext("Locked"), counts.locked}
      ],
      fn {view, _word, _label, _count} -> view in views end
    )
  end

  defp sort_words(:default, default), do: default
  defp sort_words(:host, _default), do: gettext("Host")
  defp sort_words(:used, _default), do: gettext("Most used")
  defp sort_words(:recent, _default), do: gettext("Recently added")

  defp token_key(token), do: token |> RuleList.token_text() |> String.split(":", parts: 2) |> hd()

  defp token_value(token),
    do: token |> RuleList.token_text() |> String.split(":", parts: 2) |> List.last()

  defp seen_of(activity, row), do: Map.get(activity, row.id, %{allowed: 0, denied: 0})

  @doc """
  One rule, one line (docs/ui.md, Lists): its mark, the host in mono (the title), its paths,
  where it is written (`source`), its use in the last 14 days, who added it and when, a
  faint lock when it is locked, and its ⋯ menu. A rule not in force is struck, and says why
  where its use would be.

  `rule` is a map (`ApiaryWeb.PolicyLive.Common`): `id`, `action`, `host`, `paths`,
  `locked`, `source` (`%{key:, label:, rank:}`, with `tile`, a letter drawn before the
  label, for the level above the workspace), `own` (written where the page is: it is
  changed here), `above` (a rule of the level above the workspace: its tile in the
  Source column says `locked_tip`'s words; the lock is for a locked rule of the workspace
  alone, what the Locked view counts), `in_force`, `off` (why it is not in force, or nil), `by`, `at`,
  `locked_tip` (what the lock says), `can_change` (the reader may change it here), `act`
  (what Remove does: `:remove`, or `:restore` where a target rule gives the
  workspace's back) and `view` (`{label, path}`: where a rule written elsewhere is changed,
  or nil). The menu of a rule written here: Edit (its Edit rule page, `edit_path`; Edit
  paths of an allow for a caller that has not moved to the page), the other action, Lock or
  Unlock for an owner on the workspace's page, Remove; of a rule written elsewhere, the way
  to it.
  """
  attr :id, :string, required: true
  attr :rule, :map, required: true
  attr :source, :boolean, default: false
  attr :use?, :boolean, default: false, doc: "the use column is shown"
  attr :seen, :any, default: nil, doc: "`%{allowed:, denied:}`, or nil when not counted"
  attr :can_lock, :boolean, default: false
  attr :fresh, :any, default: nil
  attr :ruled, :boolean, default: false
  attr :edit_path, :string, default: nil, doc: "the rule's Edit rule page"

  def rule_line(assigns) do
    rule = assigns.rule

    assigns =
      assign(assigns,
        menu?: (rule.own and rule.can_change) or (not rule.own and rule.view != nil),
        lockable?: assigns.can_lock and rule.own and rule.in_force,
        glyph?: rule.locked,
        tile: rule.source[:tile]
      )

    ~H"""
    <tr
      id={@id}
      class={[
        "q-pr-row",
        @fresh && "q-fresh",
        @ruled && "q-ruled",
        !@rule.in_force && "q-pr-off"
      ]}
    >
      <td class="q-pr-mk"><.rule_mark action={@rule.action} /></td>
      <td class="q-pr-host" title={@rule.off}>
        <.host host={@rule.host} class="q-pr-h" />
        <span :if={@rule.off} class="sr-only">. {@rule.off}</span>
        <span :if={@fresh} class="q-newdot">{gettext("New in v%{version}", version: @fresh)}</span>
      </td>
      <td class="q-pr-paths"><.paths paths={@rule.paths} action={@rule.action} /></td>
      <td :if={@source} class="q-pr-src q-from-sm">
        <span :if={@tile && !@rule[:above]} class="q-tile" aria-hidden="true">{@tile}</span><span
          :if={@tile && @rule[:above]}
          id={"#{@id}-lock"}
          class="q-tile tooltip tooltip-right q-tip-wide"
          role="img"
          aria-label={@rule.locked_tip}
          data-tip={@rule.locked_tip}
        >{@tile}</span>{@rule.source.label}
      </td>
      <td :if={@use?} class="q-pr-use q-from-sm">
        <span :if={@rule.off} class="q-pr-offw q-pr-offw-full" title={@rule.off} aria-hidden="true">
          {@rule.off}
        </span>
        <span :if={@rule.off} class="q-pr-offw q-pr-offw-short" title={@rule.off} aria-hidden="true">
          {gettext("Not in force")}
        </span>
        <.seen :if={!@rule.off && @seen} seen={@seen} />
      </td>
      <td class="q-pr-by q-from-md">
        {@rule.by}<span :if={@rule.by && @rule.at}> · </span>{@rule.at && Format.day(@rule.at)}
      </td>
      <td class="q-pr-acts">
        <span
          :if={@glyph?}
          id={"#{@id}-lock"}
          class="q-pr-lock tooltip tooltip-left q-tip-wide"
          tabindex="0"
          aria-description={@rule.locked_tip}
          data-tip={@rule.locked_tip}
        ><.icon name="hero-lock-closed-micro" class="size-3" /><span class="sr-only">{gettext(
          "Locked"
        )}</span></span>
        <.row_menu
          :if={@menu?}
          id={"#{@id}-menu"}
          class="q-hov"
          label={gettext("Actions for %{host}", host: @rule.host)}
        >
          <%= if @rule.own do %>
            <.menu_item :if={@edit_path && @rule.in_force} id={"#{@id}-edit"} patch={@edit_path}>
              {gettext("Edit")}
            </.menu_item>
            <.menu_item
              :if={!@edit_path && @rule.action == "allow" && @rule.in_force}
              id={"#{@id}-paths"}
              phx-click={JS.push("edit_paths", value: %{id: @rule.id})}
            >
              {gettext("Edit paths")}
            </.menu_item>
            <.menu_item
              :if={@rule.in_force}
              id={"#{@id}-change"}
              phx-click={JS.push("change_action", value: %{id: @rule.id})}
            >
              {if @rule.action == "allow",
                do: gettext("Change to deny"),
                else: gettext("Change to allow")}
            </.menu_item>
            <.menu_item
              :if={@lockable?}
              id={"#{@id}-lock-toggle"}
              phx-click={JS.push("lock_toggle", value: %{id: @rule.id})}
            >
              {if @rule.locked, do: gettext("Unlock"), else: gettext("Lock")}
            </.menu_item>
            <.menu_divider :if={@rule.in_force} />
            <.menu_item
              id={"#{@id}-remove"}
              phx-click={JS.push("remove", value: %{id: @rule.id})}
            >
              {gettext("Remove")}
            </.menu_item>
          <% else %>
            <.menu_item id={"#{@id}-view"} navigate={elem(@rule.view, 1)}>
              {elem(@rule.view, 0)}
            </.menu_item>
          <% end %>
        </.row_menu>
      </td>
    </tr>
    """
  end

  @doc "A host in mono; the leading `*.` of a suffix in accent, with what it means on hover."
  attr :host, :string, required: true
  attr :class, :any, default: nil

  def host(%{host: "*." <> suffix} = assigns) do
    assigns = assign(assigns, :suffix, suffix)

    ~H"""
    <span
      class={["q-host tooltip q-tip-wide", @class]}
      tabindex="0"
      aria-description={
        gettext("Every host below %{suffix}, and not %{suffix} itself.", suffix: @suffix)
      }
      data-tip={gettext("Every host below %{suffix}, and not %{suffix} itself.", suffix: @suffix)}
    ><span class="q-host-w">*.</span>{@suffix}</span>
    """
  end

  def host(assigns) do
    ~H|<span class={["q-host", @class]}>{@host}</span>|
  end

  attr :paths, :any, required: true
  attr :action, :string, default: "allow"

  defp paths(%{action: "deny"} = assigns),
    do: ~H|<span class="q-every">{gettext("every path")}</span>|

  defp paths(%{paths: nil} = assigns),
    do: ~H|<span class="q-every">{gettext("every path")}</span>|

  defp paths(%{paths: []} = assigns) do
    ~H"""
    <span
      class="q-every tooltip q-tip-wide"
      tabindex="0"
      aria-description={
        gettext("The host is listed with no path: every request to it is denied under enforce.")
      }
      data-tip={
        gettext("The host is listed with no path: every request to it is denied under enforce.")
      }
    >
      {gettext("no path")}
    </span>
    """
  end

  defp paths(assigns) do
    ~H"""
    <span class="q-pr-pth"><code :for={path <- @paths} class="q-rule">{path}</code></span>
    """
  end

  attr :seen, :any, required: true

  defp seen(%{seen: %{allowed: 0, denied: 0}} = assigns) do
    ~H|<span class="q-zero">{gettext("not seen")}</span>|
  end

  defp seen(assigns) do
    ~H"""
    <span :if={@seen.allowed > 0}>
      {gettext("%{number} allowed", number: Format.number(@seen.allowed))}
    </span>
    <span :if={@seen.allowed > 0 && @seen.denied > 0}> · </span>
    <span :if={@seen.denied > 0}>
      {gettext("%{number} denied", number: Format.number(@seen.denied))}
    </span>
    <span class="sr-only">{gettext("in the last 14 days")}</span>
    """
  end

  ## Suggestions

  @doc """
  The hosts the harness declared and the policy does not cover: shown only when there is
  something to review. One click allows for the target; the caret offers the workspace and
  "Allow with paths…", the New rule page filled with the host (`new_rule_path`, a host to
  its path; without it, the composer). A suggestion: `%{host:, runs:, last_seen_at:}`;
  `allowed` holds the hosts allowed from this card since the page opened, which stay until
  navigation.
  """
  attr :id, :string, required: true
  attr :suggestions, :list, required: true
  attr :covered, :list, default: [], doc: "[%{host:, by:, source:}]: declared and already allowed"
  attr :allowed, :any, default: %{}, doc: "%{host => rule id}"

  attr :observing, :boolean,
    default: false,
    doc: "the target observes: a host no rule names is let through"

  attr :above, :string, default: nil, doc: "the name of the level above the workspace, or nil"

  attr :new_rule_path, :any,
    default: nil,
    doc: "a host to its New rule page, Paths focused: \"Allow with paths…\""

  def suggestions(assigns) do
    open = Enum.reject(assigns.suggestions, &Map.has_key?(assigns.allowed, &1.host))
    assigns = assign(assigns, :open, open)

    ~H"""
    <.sect
      :if={@suggestions != []}
      id={@id}
      title={gettext("Declared by the harness")}
      count={
        if @open == [],
          do: gettext("all allowed"),
          else:
            ngettext("%{number} to review", "%{number} to review", length(@open),
              number: Format.number(length(@open))
            )
      }
    >
      <:trailing>
        <button
          :if={length(@open) > 1}
          id={"#{@id}-all"}
          type="button"
          class="btn btn-xs"
          phx-click="suggest_allow_all"
        >
          {if length(@open) == 2,
            do: gettext("Allow both here"),
            else:
              ngettext("Allow all %{number} here", "Allow all %{number} here", length(@open),
                number: Format.number(length(@open))
              )}
        </button>
      </:trailing>
      <:description>
        {gettext(
          "Hosts the runtime says it needs, from the policy applied events of this target's latest runs."
        )}
        {gettext("A declaration allows nothing by itself.")}
      </:description>
      <div :for={suggestion <- @suggestions} id={suggestion_id(suggestion.host)} class="q-sugg-row">
        <span class="q-rcell">
          <.rule_mark action={
            if Map.has_key?(@allowed, suggestion.host), do: "allow", else: "pending"
          } />
          <span class="q-host truncate" title={suggestion.host}>{middle(suggestion.host)}</span>
        </span>
        <span class="q-sugg-what">
          <.rich text={declared_sentence(suggestion.runs)} />
          <.suggestion_record suggestion={suggestion} observing={@observing} />
        </span>
        <span :if={!Map.has_key?(@allowed, suggestion.host)} class="q-sugg-acts">
          <span
            id={"#{suggestion_id(suggestion.host)}-menu"}
            class="q-btn-split dropdown dropdown-end"
            phx-hook="Menu"
            phx-mounted={JS.ignore_attributes(["class"])}
          >
            <button
              id={"#{suggestion_id(suggestion.host)}-allow"}
              type="button"
              class="btn btn-xs"
              phx-click={JS.push("suggest_allow", value: %{host: suggestion.host, level: "target"})}
            >
              {gettext("Allow here")}
            </button>
            <button
              type="button"
              class="btn btn-xs"
              aria-haspopup="menu"
              aria-expanded="false"
              aria-label={gettext("More ways to allow %{host}", host: suggestion.host)}
              phx-mounted={JS.ignore_attributes(["aria-expanded"])}
            >
              <.icon name="hero-chevron-down-micro" class="size-3" />
            </button>
            <ul class="menu menu-sm dropdown-content right-0 z-20 mt-1 w-48" role="menu">
              <li role="none">
                <button
                  type="button"
                  role="menuitem"
                  tabindex="-1"
                  data-menu-close
                  phx-click={
                    JS.push("suggest_allow", value: %{host: suggestion.host, level: "workspace"})
                  }
                >
                  {gettext("Allow for the workspace")}
                </button>
              </li>
              <li role="none">
                <.link
                  :if={@new_rule_path}
                  id={"#{suggestion_id(suggestion.host)}-paths"}
                  role="menuitem"
                  tabindex="-1"
                  data-menu-close
                  patch={@new_rule_path.(suggestion.host)}
                >
                  {gettext("Allow with paths…")}
                </.link>
                <button
                  :if={!@new_rule_path}
                  type="button"
                  role="menuitem"
                  tabindex="-1"
                  data-menu-close
                  phx-click={JS.push("composer_use", value: %{host: suggestion.host, focus: "paths"})}
                >
                  {gettext("Allow with paths…")}
                </button>
              </li>
            </ul>
          </span>
        </span>
        <span :if={Map.has_key?(@allowed, suggestion.host)} class="q-sugg-acts">
          <span class="q-done" id={"#{suggestion_id(suggestion.host)}-done"} tabindex="-1">
            <.icon name="hero-check-micro" class="size-3" />{allowed_where(@allowed[suggestion.host])}
          </span>
        </span>
      </div>
      <:footer :if={@covered != []}>
        <span id={"#{@id}-covered"}><.rich text={covered_sentence(@covered, @above)} /></span>
      </:footer>
    </.sect>
    """
  end

  attr :suggestion, :map, required: true
  attr :observing, :boolean, required: true

  # What the record says of a declared host, when it could be counted; nothing when not.
  defp suggestion_record(%{suggestion: %{allowed: allowed, denied: denied}} = assigns)
       when is_integer(allowed) and is_integer(denied) do
    ~H"""
    <span :if={@suggestion.denied > 0} class="q-bad">
      {gettext("Denied %{times}.", times: times(@suggestion.denied))}
    </span>
    <span :if={@suggestion.allowed > 0}>
      {gettext("Let through %{times} with no rule.", times: times(@suggestion.allowed))}
    </span>
    <span :if={@suggestion.allowed == 0 && @suggestion.denied == 0}>
      {gettext("No run has tried to reach it in the last 7 days.")}
    </span>
    """
  end

  defp suggestion_record(assigns), do: ~H""

  defp declared_sentence(runs) do
    rich_gettext("Declared by the %{harness} in %{runs}.",
      harness: {:term, gettext("harness"), harness_tip()},
      runs: {:b, ngettext("%{number} run", "%{number} runs", runs, number: Format.number(runs))}
    )
  end

  defp times(1), do: gettext("once")

  defp times(n),
    do: ngettext("%{number} time", "%{number} times", n, number: Format.number(n))

  # The declared hosts already allowed, each with what allows it, in one sentence.
  defp covered_sentence(covered, above) do
    rich_ngettext(
      "%{number} more declared host is already allowed: %{hosts}.",
      "%{number} more declared hosts are already allowed: %{hosts}.",
      length(covered),
      hosts: covered |> Enum.map(&covered_by(&1, above)) |> Enum.intersperse(", "),
      number: Format.number(length(covered))
    )
  end

  defp covered_by(%{host: host, by: host, source: :organisation}, above),
    do: rich_gettext("%{host} by %{name}", host: {:code, host}, name: above || "?")

  defp covered_by(%{host: host, by: by, source: :organisation}, above),
    do:
      rich_gettext("%{host} by %{name}'s %{rule}",
        host: {:code, host},
        rule: by,
        name: above || "?"
      )

  defp covered_by(covered, _above), do: covered_by(covered)

  defp covered_by(%{host: host, by: host, source: :workspace}),
    do: rich_gettext("%{host} by the workspace", host: {:code, host})

  defp covered_by(%{host: host, by: host}),
    do: rich_gettext("%{host} by this target", host: {:code, host})

  defp covered_by(%{host: host, by: by, source: :workspace}),
    do: rich_gettext("%{host} by the workspace's %{rule}", host: {:code, host}, rule: by)

  defp covered_by(%{host: host, by: by}),
    do: rich_gettext("%{host} by this target's %{rule}", host: {:code, host}, rule: by)

  defp allowed_where(%{level: "workspace"}), do: gettext("Allowed for the workspace")
  defp allowed_where(_allowed), do: gettext("Allowed here")

  @doc "The DOM id of a suggestion's row."
  def suggestion_id(host), do: "sg-#{:erlang.phash2(host, 4_294_967_296)}"

  defp harness_tip,
    do:
      pgettext(
        "plain",
        "What the runtime needs: hosts it declares in the policy applied event. Declared hosts are reported, never allowed by that."
      )

  defp middle(host) when byte_size(host) > 48,
    do: String.slice(host, 0, 22) <> "…" <> String.slice(host, -22, 22)

  defp middle(host), do: host

  ## History

  @doc """
  The changes of a page of history, grouped by day, newest first. A change row is a
  native `<details>`; opening one patches `?change=`, and the page computes its diff.
  `changes` are maps: `id`, `sentence` (rich, its subject the author's letter), `origin`
  (a faint second line or nil), `at`, `version`, `digest`, `navigate` (the version page), `workspace` (a change
  of the workspace shown in a target's history), `patch`, `close`.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :changes, :list, required: true
  attr :open, :any, default: nil, doc: "the id of the open change"
  attr :diff, :any, default: nil
  attr :now, :any, required: true

  def change_list(assigns) do
    assigns =
      assign(
        assigns,
        :days,
        Enum.chunk_by(assigns.changes, &DateTime.to_date(Format.local(&1.at)))
      )

    ~H"""
    <section id={@id} class="q-sect" aria-label={@label}>
      <div :for={day <- @days} class="contents">
        <div class="q-day">{Format.day_heading(hd(day).at, @now)}</div>
        <.change_row
          :for={change <- day}
          id={"chg-#{change.id}"}
          change={change}
          open={@open == change.id}
          diff={@open == change.id && @diff}
        />
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :change, :map, required: true
  attr :open, :boolean, default: false
  attr :diff, :any, default: nil

  def change_row(assigns) do
    ~H"""
    <details id={@id} class="q-chg" open={@open} phx-hook="ChangeRow" data-open={to_string(@open)}>
      <summary
        id={"#{@id}-summary"}
        phx-click={JS.patch(if @open, do: @change.close, else: @change.patch)}
      >
        <.icon name="hero-chevron-right-micro" class="q-chg-chev size-3" />
        <span class="q-chg-say">
          <.rich text={@change.sentence} />
          <small :if={@change.origin}>{@change.origin}</small>
        </span>
        <span class="q-chg-when">
          <RunComponents.relative_time at={@change.at} />
          <.source_chip
            :if={@change.workspace}
            source={:workspace}
            label={gettext("workspace")}
            class="q-src-xs"
          />
        </span>
        <span class="q-chg-v">
          <.version_pill
            :if={@change.version}
            size="sm"
            version={@change.version}
            digest={@change.digest}
          />
          <span :if={!@change.version} class="q-nov">{gettext("no new version")}</span>
        </span>
      </summary>
      <.policy_diff :if={@open && @diff} id={"#{@id}-diff"} diff={@diff} />
    </details>
    """
  end

  @doc """
  The diff of a change, or between two versions: the change in the page's words, and
  a line diff of the rendered document. `diff`: `%{rules: [{:add | :del | :ctx, rich}],
  document: [{:add | :del | :ctx, text}], from:, to:, summary:, navigate:, bytes:}`.
  """
  attr :id, :string, required: true
  attr :diff, :map, required: true

  def policy_diff(assigns) do
    ~H"""
    <div id={@id} class="q-diffbox">
      <div class="q-diffbar">
        <.version_pill
          :if={@diff.from}
          size="sm"
          version={@diff.from.version}
          digest={@diff.from.digest}
        />
        <.icon :if={@diff.from && @diff.to} name="hero-arrow-right-micro" class="size-3 text-faint" />
        <.version_pill :if={@diff.to} size="sm" version={@diff.to.version} digest={@diff.to.digest} />
        <span>{@diff.summary}</span>
        <span class="grow"></span>
        <.link :if={@diff.navigate} navigate={@diff.navigate} class="q-link">
          {gettext("Open v%{version}", version: @diff.to.version)}
        </.link>
      </div>
      <div class="q-dpanel">
        <div>
          <span>{gettext("rules")}</span><span>{changes(
            Enum.count(@diff.rules, &(elem(&1, 0) != :ctx))
          )}</span>
        </div>
        <div class="q-dlines q-dlines-sem">
          <.diff_line :for={{kind, text} <- @diff.rules} kind={kind}>
            <.rich text={text} />
          </.diff_line>
        </div>
      </div>
      <div :if={@diff.document} class="q-dpanel">
        <div>
          <span>{gettext("document")}</span><span>{ngettext(
            "application/json · %{number} byte",
            "application/json · %{number} bytes",
            @diff.bytes,
            number: Format.number(@diff.bytes)
          )}</span>
        </div>
        <.diff_lines lines={@diff.document} label={gettext("Difference of the rendered document")} />
      </div>
      <div :if={!@diff.document} class="q-dpanel">
        <div><span>{gettext("document")}</span><span>{gettext("unchanged")}</span></div>
        <div class="q-dlines q-dlines-sem">
          <.diff_line kind={:ctx}>
            {gettext("The rendered bytes stayed the same, so no version was made.")}
          </.diff_line>
        </div>
      </div>
    </div>
    """
  end

  @doc "The lines of a document diff: a gutter character, an `sr-only` word, JSON keys in accent."
  attr :lines, :list, required: true
  attr :label, :string, required: true
  attr :id, :string, default: nil

  def diff_lines(assigns) do
    ~H"""
    <div id={@id} class="q-dlines" role="region" aria-label={@label} tabindex="0">
      <.diff_line :for={{kind, text} <- @lines} kind={kind}><.json_line text={text} /></.diff_line>
    </div>
    """
  end

  @doc """
  diff_line/1 is one line of a diff: its gutter character, `+`, `−` or none for `:add`,
  `:del` and `:ctx`, the word a screen reader says for the first two, and the line.
  """
  attr :kind, :atom, required: true, values: [:add, :del, :ctx]
  slot :inner_block, required: true

  def diff_line(assigns) do
    ~H"""
    <div class={[@kind == :add && "q-add", @kind == :del && "q-del", @kind == :ctx && "q-ctx"]}>
      <i aria-hidden="true">{gutter(@kind)}</i>
      <span><span :if={@kind == :add} class="sr-only">{gettext("Added:")}</span><span
        :if={@kind == :del}
        class="sr-only"
      >{gettext("Removed:")} </span>{render_slot(@inner_block)}</span>
    </div>
    """
  end

  defp changes(n),
    do: ngettext("%{number} change", "%{number} changes", n, number: Format.number(n))

  defp gutter(:add), do: "+"
  defp gutter(:del), do: "−"
  defp gutter(_ctx), do: ""

  attr :text, :string, required: true

  @doc "One line of indented JSON or YAML, its leading key in accent."
  def json_line(assigns) do
    {indent, key, rest} =
      case Regex.run(~r/\A(\s*(?:- )?)("[^"]*"|[A-Za-z_][\w.-]*)(:.*)\z/s, assigns.text) do
        [_, indent, key, rest] -> {indent, key, rest}
        _ -> {assigns.text, nil, ""}
      end

    assigns = assign(assigns, indent: indent, key: key, rest: rest)

    ~H|{@indent}<span :if={@key} class="q-k">{@key}</span>{@rest}|
  end

  @doc "A text of JSON or YAML, a block per line: keys in accent, comment lines faint."
  attr :id, :string, required: true
  attr :text, :string, required: true

  def code_lines(assigns) do
    assigns =
      assign(assigns, :lines, assigns.text |> String.trim_trailing("\n") |> String.split("\n"))

    ~H"""
    <pre id={@id} class="q-code-lines" tabindex="0"><span
        :for={line <- @lines}
        class={["q-line", String.starts_with?(String.trim_leading(line), "#") && "q-c"]}
      ><.json_line text={line} /></span></pre>
    """
  end

  @doc "A code well with a caption bar: the document, the served bytes, an export."
  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :caption, required: true
  slot :actions
  slot :inner_block, required: true

  def doc_well(assigns) do
    ~H"""
    <div id={@id} class={["q-docwell", @class]}>
      <div class="q-docwell-bar">
        <span class="min-w-0 truncate">{render_slot(@caption)}</span>
        <span class="flex flex-none gap-0.5">{render_slot(@actions)}</span>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end
end

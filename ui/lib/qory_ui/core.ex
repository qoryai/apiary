defmodule QoryUI.Core do
  @moduledoc """
  The core components: the mark, messages, buttons and copying, the theme choice, people,
  what a page shows (`card/1`, `steps/1`, `empty_state/1`, `badge/1`, `code_block/1`), links
  out and icons.

  daisyUI 5 components with Qory's overrides and tokens from `priv/css`: `border-line`,
  `text-muted`, `text-faint`, `bg-code`, the `*-soft` pairs, `shadow-xs`, `shadow-pop`,
  `shadow-modal`, and daisyUI's `rounded-selector`, `rounded-field`, `rounded-box`.

  Icons come from [Heroicons](https://heroicons.com), see `icon/1`.
  """
  use Phoenix.Component
  use Gettext, backend: QoryUI.Gettext

  alias Phoenix.LiveView.JS

  ## Brand

  @doc """
  The mark: one cell of comb with a tail, a hexagon that reads as a Q. The body
  takes `primary` and the tail `base-content`, so it is right in both themes.
  """
  attr :class, :any, default: "size-[22px]"

  def logo_mark(assigns) do
    ~H"""
    <svg viewBox="0 0 32 32" aria-hidden="true" class={["flex-none", @class]}>
      <path
        fill="var(--color-primary)"
        fill-rule="evenodd"
        d="M16 2.2 27.95 9.1v13.8L16 29.8 4.05 22.9V9.1L16 2.2Zm0 7.6-5.37 3.1v6.2L16 22.2l5.37-3.1v-6.2L16 9.8Z"
      />
      <path fill="var(--color-base-content)" d="m17.35 17.1 2.6-1.5 6.2 10.74-2.6 1.5z" />
    </svg>
    """
  end

  @doc """
  The mark with the product's name (`name`), as a link to `/`; a name too long for its
  place ends in an ellipsis and shows whole on hover. `sm` has a 22 px mark, `lg` a 28 px
  mark; `xs` is an 18 px mark with a grey wordmark, a signature rather than a heading.
  """
  attr :class, :any, default: nil
  attr :href, :string, default: "/"
  attr :size, :string, default: "sm", values: ~w(xs sm lg)
  attr :name, :string, required: true, doc: "the product's name"

  def brand(assigns) do
    ~H"""
    <a
      href={@href}
      class={[
        "inline-flex max-w-full min-w-0 items-center gap-2 rounded-field",
        if(@size == "xs",
          do: "text-muted transition-colors hover:text-base-content",
          else: "text-base-content"
        ),
        @class
      ]}
    >
      <.logo_mark class={
        case @size do
          "xs" -> "size-[18px]"
          "sm" -> "size-[22px]"
          "lg" -> "size-7"
        end
      } />
      <span
        title={@name}
        class={[
          "min-w-0 truncate tracking-[-0.03em]",
          case @size do
            "xs" -> "text-[13px]/[18px] font-medium"
            "sm" -> "text-base/5 font-semibold"
            "lg" -> "text-[19px]/6 font-semibold"
          end
        ]}
      >
        {@name}
      </span>
    </a>
    """
  end

  @doc """
  A word of the product's with its standard term on hover and focus.

      <.term word="wall" standard="The enclosure the agent runs in." />
  """
  attr :word, :string, required: true
  attr :standard, :string, required: true, doc: "the standard term, or what the word means"
  attr :class, :any, default: nil

  def term(assigns) do
    ~H"""
    <abbr
      class={["term tooltip", @class]}
      tabindex="0"
      data-tip={@standard}
      aria-label={"#{@word} (#{@standard})"}
    >{@word}</abbr>
    """
  end

  ## Feedback

  @doc """
  Renders a flash notice as a toast. The toast stays neutral; only the icon
  carries colour. A message of two sentences shows the first as the title and
  the rest as a muted second line.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash id="client-error" kind={:error} title="Connection lost." spinner hidden>
        Reconnecting.
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :spinner, :boolean, default: false, doc: "a spinner in place of the dismiss button"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)
    flash_msg = Phoenix.Flash.get(assigns.flash, assigns.kind)

    {title, body} =
      cond do
        assigns.title -> {assigns.title, nil}
        is_binary(flash_msg) -> split_sentences(flash_msg)
        true -> {nil, nil}
      end

    assigns =
      assign(assigns,
        toast_title: title,
        toast_body: body,
        dismiss: JS.push("lv:clear-flash", value: %{key: assigns.kind}) |> hide("##{assigns.id}")
      )

    ~H"""
    <div
      :if={@toast_title}
      id={@id}
      role={if @kind == :info, do: "status", else: "alert"}
      phx-hook={@kind == :info && !@spinner && "Toast"}
      data-dismiss={@kind == :info && !@spinner && @dismiss}
      class="pointer-events-auto grid w-full grid-cols-[16px_1fr_auto] items-start gap-2.5 rounded-box bg-base-100 p-3 text-[13px]/[18px] shadow-pop sm:w-[360px]"
      {@rest}
    >
      <.icon
        :if={@kind == :info}
        name="hero-check-circle-micro"
        class="mt-px size-4 text-success"
      />
      <.icon
        :if={@kind == :error}
        name="hero-exclamation-triangle-micro"
        class="mt-px size-4 text-error"
      />
      <div class="min-w-0 break-words">
        <p class="font-medium">{@toast_title}</p>
        <p :if={@toast_body} class="text-muted">{@toast_body}</p>
        <p :if={@inner_block != []} class="text-muted">{render_slot(@inner_block)}</p>
      </div>
      <span :if={@spinner} class="loading loading-spinner mt-px size-3.5 text-faint" />
      <.tooltip :if={!@spinner} tip={gettext("Dismiss")} placement="left" class="-m-0.5">
        <button
          type="button"
          phx-click={@dismiss}
          class="grid size-5 cursor-pointer place-items-center rounded-selector text-faint transition-colors hover:bg-base-300 hover:text-base-content"
          aria-label={gettext("Dismiss")}
        >
          <.icon name="hero-x-mark-micro" class="size-4" />
        </button>
      </.tooltip>
    </div>
    """
  end

  # "build-01 is revoked. Machines using it fail." -> {"build-01 is revoked.", "Machines ..."}
  defp split_sentences(msg) do
    case String.split(msg, ~r/(?<=[.?])\s+(?=[A-Z])/, parts: 2) do
      [title, body] -> {title, body}
      [title] -> {title, nil}
    end
  end

  @doc """
  Shows the flash group as toasts, bottom-right.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div
      id={@id}
      aria-live="polite"
      class="toast toast-end toast-bottom pointer-events-none z-[60] p-4 max-sm:inset-x-0 sm:p-6"
    >
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("Connection lost.")}
        spinner
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Reconnecting. Your changes are safe.")}
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong on our side.")}
        spinner
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Reconnecting.")}
      </.flash>
    </div>
    """
  end

  @doc """
  An inline notice: a soft fill, an icon, no close button. `:success` says a thing the
  reader waited for has happened.
  """
  attr :kind, :atom, default: :info, values: [:info, :warning, :error, :success]
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def notice(assigns) do
    ~H"""
    <div
      role={if @kind == :error, do: "alert", else: "note"}
      class={[
        "alert alert-soft",
        @kind == :info && "bg-info-soft text-info-soft-content",
        @kind == :warning && "bg-primary-soft text-primary-soft-content",
        @kind == :error && "bg-error-soft text-error-soft-content",
        @kind == :success && "bg-success-soft text-success-soft-content",
        @class
      ]}
    >
      <.icon
        name={
          case @kind do
            :info -> "hero-information-circle-micro"
            :warning -> "hero-exclamation-triangle-micro"
            :error -> "hero-exclamation-circle-micro"
            :success -> "hero-check-circle-micro"
          end
        }
        class="mt-px size-4"
      />
      <div class="min-w-0 [&_strong]:font-semibold">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc """
  A tooltip around an icon-only control. Never holds essential information:
  the control's `aria-label` carries the same words.
  """
  attr :tip, :string, required: true

  attr :done, :string,
    default: nil,
    doc:
      "what the tooltip reads while the copy button inside it confirms a copy (`data-tip-done`)"

  attr :placement, :string, default: "top", values: ~w(top bottom left right)
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def tooltip(assigns) do
    ~H"""
    <span
      class={[
        "tooltip inline-flex",
        @placement == "bottom" && "tooltip-bottom",
        @placement == "left" && "tooltip-left",
        @placement == "right" && "tooltip-right",
        @class
      ]}
      data-tip={@tip}
      data-tip-done={@done}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  ## Buttons

  @doc """
  Renders a button, or a link styled as one when `href`, `navigate` or `patch` is given.

  `loading_text` is the gerund shown with a spinner while the button's form
  submits or its click is in flight; the button keeps its width. A `link` button, a
  row's text action, takes none: its words stay while it is in flight.

  ## Examples

      <.button variant="primary" loading_text="Saving">Save</.button>
      <.button navigate="/">Back</.button>
      <.button variant="danger" phx-click="revoke" loading_text="Revoking">Revoke key</.button>
  """
  attr :rest, :global,
    include: ~w(href navigate patch method download name value disabled type form)

  attr :class, :any, default: nil

  attr :variant, :string,
    default: "default",
    values: ~w(primary default ghost danger danger-ghost link)

  attr :size, :string, default: "sm", values: ~w(xs sm md)
  attr :loading_text, :string, default: nil
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    assigns = assign(assigns, :classes, button_classes(assigns))

    # `disabled` means nothing on a link: a disabled button with a path is a real
    # `<button disabled>`, so it is neither focusable nor announced as a link.
    if (rest[:href] || rest[:navigate] || rest[:patch]) && !rest[:disabled] do
      ~H"""
      <.link class={@classes} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      assigns =
        if rest[:disabled],
          do:
            update(assigns, :rest, &Map.drop(&1, [:href, :navigate, :patch, :method, :download])),
          else: assigns

      ~H"""
      <button
        class={@classes}
        data-busy={@loading_text && @variant != "link" && ""}
        {@rest}
      >
        <%= if @loading_text && @variant != "link" do %>
          <span class="btn-label">{render_slot(@inner_block)}</span>
          <span class="btn-busy" aria-hidden="true">
            <span class="loading loading-spinner loading-xs" />{@loading_text}
          </span>
        <% else %>
          {render_slot(@inner_block)}
        <% end %>
      </button>
      """
    end
  end

  defp button_classes(%{variant: "link"} = assigns) do
    [
      "cursor-pointer rounded-selector font-medium text-accent underline decoration-transparent",
      "underline-offset-[3px] transition-colors hover:decoration-current",
      assigns.class
    ]
  end

  defp button_classes(assigns) do
    [
      "btn",
      "btn-#{assigns.size}",
      case assigns.variant do
        "primary" -> "btn-primary"
        "default" -> nil
        "ghost" -> "btn-ghost"
        "danger" -> "btn-error"
        "danger-ghost" -> "btn-ghost btn-danger"
      end,
      assigns.class
    ]
  end

  @doc """
  A copy-to-clipboard button. Copies `text`, or the text content of the
  element `target` selects, via the CopyToClipboard hook. `icon_only` renders
  a square button with a tooltip; with `done_tip` the tooltip reads Copied while the copy
  is confirmed.
  """
  attr :id, :string, required: true
  attr :text, :string, default: nil
  attr :target, :string, default: nil, doc: "a CSS selector whose text content is copied"
  attr :label, :string, default: nil, doc: "defaults to Copy"
  attr :icon_only, :boolean, default: false

  attr :done_tip, :boolean,
    default: false,
    doc: "with `icon_only`: the tooltip reads Copied while the copy is confirmed"

  attr :placement, :string, default: "top"
  attr :class, :any, default: nil

  def copy_button(%{label: nil} = assigns),
    do: copy_button(assign(assigns, :label, gettext("Copy")))

  def copy_button(%{icon_only: true} = assigns) do
    ~H"""
    <.tooltip
      tip={@label}
      done={@done_tip && gettext("Copied")}
      placement={@placement}
      class={@class}
    >
      <button
        id={@id}
        type="button"
        phx-hook="CopyToClipboard"
        data-copied-words={gettext("Copied")}
        data-copy={@text}
        data-copy-target={@target}
        class="copy-btn btn btn-ghost btn-xs btn-square"
        aria-label={@label}
      >
        <span class="copy-idle"><.icon name="hero-clipboard-document" class="size-4" /></span>
        <span class="copy-done"><.icon name="hero-check-micro" class="size-4" /></span>
        <span class="sr-only" aria-live="polite"></span>
      </button>
    </.tooltip>
    """
  end

  def copy_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-hook="CopyToClipboard"
      data-copied-words={gettext("Copied")}
      data-copy={@text}
      data-copy-target={@target}
      class={["copy-btn btn btn-ghost btn-xs btn-keep font-sans", @class]}
    >
      <span class="copy-idle">
        <.icon name="hero-clipboard-document" class="size-4" />{@label}
      </span>
      <span class="copy-done"><.icon name="hero-check-micro" class="size-4" />{gettext("Copied")}</span>
      <span class="sr-only" aria-live="polite"></span>
    </button>
    """
  end

  @doc """
  A terminal command that the reader runs, on a separate line in code font, with an icon
  Copy beside it. Copy writes `command` to the clipboard with leading and trailing
  whitespace trimmed; the component adds no prompt sign, so pass the command without
  one. `id` must be unique on the page; the command is `<id>-text` and Copy is
  `<id>-copy`.

      <.command_line id="get-key-command" command="claude setup-token" />
  """
  attr :id, :string, required: true
  attr :command, :string, required: true, doc: "the command, as the reader types it"
  attr :class, :any, default: nil

  def command_line(assigns) do
    assigns = update(assigns, :command, &String.trim/1)

    ~H"""
    <div
      id={@id}
      class={[
        "flex min-w-0 items-start gap-2 rounded-box border border-line bg-base-200 py-1.5 pr-1.5 pl-3 text-left",
        @class
      ]}
    >
      <code
        id={"#{@id}-text"}
        class="q-mono min-w-0 flex-1 py-0.5 text-[12.5px]/5 break-all text-base-content"
      >{@command}</code>
      <.copy_button
        id={"#{@id}-copy"}
        text={@command}
        label={gettext("Copy command")}
        icon_only
        done_tip
      />
    </div>
    """
  end

  ## The theme

  @doc """
  The theme toggle: an icon-only button showing the theme on screen, opening
  the three-way menu (Auto, Light, Dark). Its tooltip opens to the left, or below, as
  in a top bar.
  """
  attr :tooltip, :string, default: "tooltip-left", values: ~w(tooltip-left tooltip-bottom)

  def theme_menu(assigns) do
    ~H"""
    <div
      id="theme-menu"
      class="theme-menu dropdown dropdown-end"
      phx-hook="Menu"
      phx-mounted={JS.ignore_attributes(["class"])}
    >
      <button
        id="theme-menu-button"
        type="button"
        class={["tooltip btn btn-ghost btn-square inline-flex", @tooltip]}
        data-tip={gettext("Theme")}
        aria-label={gettext("Theme")}
        aria-haspopup="menu"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <.icon name="hero-sun" class="size-4 dark:hidden" />
        <.icon name="hero-moon" class="hidden size-4 dark:inline-block" />
      </button>
      <ul
        class="menu menu-sm dropdown-content mt-1.5 w-40 min-w-0"
        role="menu"
        aria-label={gettext("Theme")}
      >
        <li
          :for={
            {theme, icon, label} <- [
              {"system", "hero-computer-desktop", gettext("Auto")},
              {"light", "hero-sun", gettext("Light")},
              {"dark", "hero-moon", gettext("Dark")}
            ]
          }
          role="none"
        >
          <button
            id={"theme-menu-#{theme}"}
            type="button"
            role="menuitemradio"
            tabindex="-1"
            phx-click={JS.dispatch("phx:set-theme")}
            phx-mounted={JS.ignore_attributes(["aria-checked"])}
            data-phx-theme={theme}
            aria-checked="false"
            data-menu-close
          >
            <.icon name={icon} class="size-4" />
            <span class="flex-1">{label}</span>
            <.icon name="hero-check-micro" class="theme-check size-4 !text-base-content" />
          </button>
        </li>
      </ul>
    </div>
    """
  end

  ## People and organisations

  @doc """
  A placeholder avatar: the first letter of a name. People are round, an
  organisation is square.

  Without `email` it is decorative and hidden from screen readers: the name is always
  beside it, as in a list of people.

  With `email` it stands for a person in a line of text, in place of their name:

    * an address shows its first character, upper-cased by Unicode rules, a digit or a
      symbol as it is, in an `<abbr>` whose tooltip and accessible name are the address;
      the address is also in visually hidden text where the letter is, and the letter is
      hidden from screen readers;
    * the `<abbr>` is a tab stop, except with `in_link`, inside a link, a button or a row
      that opens, which may hold no focusable element;
    * the reader's address (`reader`, or `kind` `self`) has the account menu's colour,
      and its tooltip and accessible name read "dana@example.com (you)";
    * nil is nothing. An application that has words for a deleted account draws them
      without this.

      <.avatar email={@email} reader={@user.email} size="xs" />
  """
  attr :name, :string, default: nil

  attr :email, :string,
    doc:
      "the address of the person it stands for in a line of text, drawn as an `<abbr>`; nil draws nothing"

  attr :reader, :string, default: nil, doc: "with `email`: the reader's address"

  attr :in_link, :boolean,
    default: false,
    doc: "with `email`: inside a link, a button or a row that opens, so it is no tab stop"

  attr :kind, :string, default: "person", values: ~w(person self organisation pending)
  attr :size, :string, default: "sm", values: ~w(xs sm md lg)
  attr :class, :any, default: nil

  def avatar(%{email: email} = assigns) when email in [nil, ""], do: ~H""

  def avatar(%{email: email} = assigns) do
    you = assigns.kind == "self" or email == assigns.reader

    assigns =
      assign(assigns,
        you: you,
        hint: if(you, do: gettext("%{email} (you)", email: email), else: email),
        letter: email |> String.first() |> String.upcase()
      )

    ~H"""
    <abbr
      class={["term tooltip inline-flex flex-none rounded-full align-middle !no-underline", @class]}
      tabindex={!@in_link && "0"}
      data-tip={@hint}
      aria-label={@hint}
    ><span
      aria-hidden="true"
      class={[
        "grid place-items-center rounded-full font-semibold uppercase leading-none",
        @size == "xs" && "size-[18px] text-[10.5px]",
        @size == "sm" && "size-6 text-[11px]",
        @size == "md" && "size-7 text-xs",
        @size == "lg" && "size-8 text-[13px]",
        if(@you,
          do: "bg-primary-soft text-primary-soft-content",
          else: "bg-base-300 text-muted ring-1 ring-inset ring-line"
        )
      ]}
    >{@letter}</span><span class="sr-only">{@hint}</span></abbr>
    """
  end

  def avatar(assigns) do
    ~H"""
    <span class={["avatar avatar-placeholder flex-none", @class]} aria-hidden="true">
      <div class={[
        @size == "xs" && "size-[18px] text-[10.5px]",
        @size == "sm" && "size-6 text-[11px]",
        @size == "md" && "size-7 text-xs",
        @size == "lg" && "size-8 text-[13px]",
        @kind == "person" && "rounded-full bg-base-300 text-muted ring-1 ring-inset ring-line",
        @kind == "self" && "rounded-full bg-primary-soft text-primary-soft-content",
        @kind == "organisation" && @size == "xs" && "rounded-selector bg-neutral text-neutral-content",
        @kind == "organisation" && @size != "xs" && "rounded-field bg-neutral text-neutral-content",
        @kind == "pending" &&
          "rounded-full border border-dashed border-line-field bg-transparent text-faint"
      ]}>
        <%= if @kind == "pending" do %>
          <.icon name="hero-envelope" class="size-3.5" />
        <% else %>
          {String.first(@name || "?")}
        <% end %>
      </div>
    </span>
    """
  end

  ## Data display

  @doc """
  A bordered box with an optional header row and footer bar. Static cards
  never react to hover. Do not nest cards.
  """
  attr :class, :any, default: nil
  attr :padding, :boolean, default: true
  attr :rest, :global
  slot :inner_block, required: true
  slot :title
  slot :actions
  slot :footer

  def card(assigns) do
    ~H"""
    <section class={["card card-border bg-base-100 shadow-xs", @class]} {@rest}>
      <div
        :if={@title != []}
        class="flex min-h-[51px] flex-wrap items-center justify-between gap-x-3 gap-y-2 border-b border-line px-5 py-2"
      >
        <h2 class="text-[15px]/[22px] font-semibold tracking-[-0.006em]">
          {render_slot(@title)}
        </h2>
        <div :if={@actions != []} class="flex items-center gap-2">{render_slot(@actions)}</div>
      </div>
      <div class={@padding && "grid gap-4 p-5"}>
        {render_slot(@inner_block)}
      </div>
      <div
        :if={@footer != []}
        class="flex flex-wrap items-center justify-between gap-3 rounded-b-box border-t border-line bg-base-200 px-5 py-3 text-[12.5px]/[18px] text-muted"
      >
        {render_slot(@footer)}
      </div>
    </section>
    """
  end

  @doc """
  Summary figures as one bordered object with internal dividers.

      <.stats>
        <.stat label="Members" value={3} hint="active" navigate={~p"/members"} />
      </.stats>
  """
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def stats(assigns) do
    ~H"""
    <div class={["stats border border-line bg-base-100 shadow-xs", @class]}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :hint, :string, default: nil
  attr :navigate, :string, default: nil

  def stat(%{navigate: nil} = assigns) do
    ~H"""
    <div id={@id} class="stat">
      <div class="stat-title">{@label}</div>
      <div class="stat-value">{@value}</div>
      <div :if={@hint} class="stat-desc">{@hint}</div>
    </div>
    """
  end

  def stat(assigns) do
    ~H"""
    <.link id={@id} navigate={@navigate} class="stat">
      <div class="stat-title">{@label}</div>
      <div class="stat-value">{@value}</div>
      <div :if={@hint} class="stat-desc">{@hint}</div>
    </.link>
    """
  end

  @doc """
  A vertical list of numbered steps. Steps before `current` are done, the step
  at `current` is the current one, the rest are to do.

      <.steps current={2}>
        <:step title="Create an access key">Label it after the machine.</:step>
      </.steps>
  """
  attr :current, :integer, default: 1
  attr :class, :any, default: nil

  slot :step, required: true do
    attr :title, :string, required: true
  end

  def steps(assigns) do
    ~H"""
    <ol class={["q-steps", @class]}>
      <li
        :for={{step, n} <- Enum.with_index(@step, 1)}
        class={[n < @current && "q-step-done", n == @current && "q-step-current"]}
        aria-current={n == @current && "step"}
      >
        <span class="q-step-disc" aria-hidden={n < @current && "true"}>
          <%= if n < @current do %>
            <.icon name="hero-check-micro" class="size-3.5" />
          <% else %>
            {n}
          <% end %>
        </span>
        <div class="min-w-0">
          <p class="text-[13.5px]/6 font-medium">
            <span :if={n < @current} class="sr-only">{gettext("Done:")}</span>
            {step.title}
          </p>
          <p :if={step.inner_block} class="text-[13px]/[18px] text-muted">{render_slot(step)}</p>
        </div>
      </li>
    </ol>
    """
  end

  @doc """
  A quiet line that says the page is waiting for something.
  """
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def listening(assigns) do
    ~H"""
    <p id={@id} class={["flex items-center gap-2.5 text-[13px]/[18px] text-muted", @class]}>
      <span class="listening-dot mx-1" aria-hidden="true" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  An empty state: what is missing and the one next step. A list whose filters hide every
  row says so in words alone, with no tile (`icon={nil}`): the filters are the subject.
  """
  attr :icon, :any, default: "hero-key", doc: "the tile's icon, a string; nil for none"
  attr :title, :string, required: true
  attr :tone, :string, default: "honey", values: ~w(honey neutral)
  attr :heading, :string, default: "h2", values: ~w(h1 h2), doc: "h1 when it titles the page"
  attr :class, :any, default: nil
  slot :inner_block
  slot :actions

  def empty_state(assigns) do
    ~H"""
    <div class={[
      "grid justify-items-center gap-1.5 rounded-box border border-dashed border-line-strong px-6 py-10 text-center",
      @class
    ]}>
      <.hex_tile :if={@icon} icon={@icon} tone={@tone} class="mb-2.5" />
      <%!-- As the page's h1 it takes the focus after a navigation, as every page's h1. --%>
      <.dynamic_tag
        tag_name={@heading}
        class="text-[15px]/[22px] font-semibold tracking-[-0.006em] outline-none"
        tabindex={@heading == "h1" && "-1"}
      >
        {@title}
      </.dynamic_tag>
      <div class="max-w-[46ch] text-[13.5px]/5 text-muted">{render_slot(@inner_block)}</div>
      <div :if={@actions != []} class="mt-3.5 flex flex-wrap justify-center gap-2">
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  @doc """
  The 44 px hexagon tile with an outline icon.
  """
  attr :icon, :string, required: true
  attr :tone, :string, default: "honey", values: ~w(honey neutral)
  attr :class, :any, default: nil

  def hex_tile(assigns) do
    ~H"""
    <div class={["hex-tile", @tone == "neutral" && "hex-tile-neutral", @class]} aria-hidden="true">
      <.icon name={@icon} class="size-5" />
    </div>
    """
  end

  @doc """
  A small label. Status badges carry a dot (`dot`), label badges do not. State
  is never colour alone: the word is always there.
  """
  attr :color, :string, default: "neutral", values: ~w(neutral success warning info error)
  attr :dot, :boolean, default: false
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={[
      "badge badge-sm",
      @dot && "badge-dot",
      @color == "success" && "border-transparent bg-success-soft text-success-soft-content",
      @color == "warning" && "border-transparent bg-primary-soft text-primary-soft-content",
      @color == "info" && "border-transparent bg-info-soft text-info-soft-content",
      @color == "error" && "border-transparent bg-error-soft text-error-soft-content",
      @class
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  @doc """
  A block of preformatted text with a file name and a copy button. YAML keys
  take the accent colour; there is no other syntax colour. Without an `id` the
  block is a preview and has no copy button.
  """
  attr :id, :string, default: nil
  attr :code, :string, required: true
  attr :label, :string, default: nil
  attr :copy_label, :string, default: nil, doc: "defaults to Copy block"

  attr :wrap, :boolean,
    default: false,
    doc: "wraps long lines, breaking anywhere, instead of scrolling them: a command shown whole"

  attr :class, :any, default: nil

  def code_block(assigns) do
    assigns = assign(assigns, :highlighted, highlight_yaml(assigns.code))

    ~H"""
    <div class={["min-w-0 overflow-hidden rounded-box border border-line bg-code", @class]}>
      <div class={[
        "flex items-center justify-between border-b border-line pl-3.5 pr-1.5 font-mono text-xs/4 text-muted",
        if(@id, do: "py-1.5", else: "py-2.5")
      ]}>
        <span>{@label}</span>
        <.copy_button
          :if={@id}
          id={"#{@id}-copy"}
          text={@code}
          label={@copy_label || gettext("Copy block")}
        />
      </div>
      <pre
        id={@id}
        tabindex="0"
        class={[
          "p-3.5 font-mono text-[12.5px]/5 [tab-size:2]",
          if(@wrap, do: "whitespace-pre-wrap break-all", else: "overflow-x-auto")
        ]}
      ><code>{@highlighted}</code></pre>
    </div>
    """
  end

  # YAML keys in accent, placeholders (runs of middle dots) faint, nothing else.
  defp highlight_yaml(code) do
    lines =
      for line <- code |> String.trim_trailing() |> String.split("\n") do
        case Regex.run(~r/^(\s*)([A-Za-z_][\w.-]*):(.*)$/, line) do
          [_, indent, key, value] ->
            [indent, ~s(<span class="code-key">), escape(key), "</span>:", yaml_value(value)]

          _ ->
            escape(line)
        end
      end

    {:safe, Enum.intersperse(lines, "\n")}
  end

  defp yaml_value(value) do
    if String.contains?(value, "··"),
      do: [~s(<span class="code-faint">), escape(value), "</span>"],
      else: escape(value)
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  @doc """
  A short inline code span, for key ids and similar. `bare` drops the well,
  for table cells.
  """
  attr :bare, :boolean, default: false
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def mono(assigns) do
    ~H"""
    <code
      phx-no-format
      class={[
        "font-mono text-[12.5px]",
        !@bare && "rounded-selector border border-line bg-code px-1.5 py-0.5",
        @class
      ]}
    >{render_slot(@inner_block)}</code>
    """
  end

  ## Links out

  @doc """
  A link to a page outside the application, which opens in a new tab: the icon shows that it
  leaves, and a screen reader hears that it opens a new tab. `rel` keeps the application's
  window and address from the page, and gives the link no weight. A url that is not
  `external_url?/1` (one with a user name or password among them), or none, renders the
  content as plain text with the same `class` and attributes, so a url from a record is
  never a `javascript:`, `data:` or relative link.
  """
  attr :href, :any, required: true, doc: "the url; nil, or one that may not be a link, for text"
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def external_link(assigns) do
    assigns = assign(assigns, :link, external_url?(assigns.href))

    ~H"""
    <a
      :if={@link}
      href={@href}
      target="_blank"
      rel="noopener noreferrer nofollow"
      class={["q-link q-ext-link", @class]}
      {@rest}
    >
      {render_slot(@inner_block)}
      <.icon name="hero-arrow-top-right-on-square-micro" class="q-ext-icon size-3" />
      <span class="sr-only">{gettext("(opens in a new tab)")}</span>
    </a>
    <span :if={!@link} class={@class} {@rest}>{render_slot(@inner_block)}</span>
    """
  end

  @doc """
  Whether `url` may be a link out: an absolute `http` or `https` url with a host, and with
  no user name or password in it.
  """
  def external_url?(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil}} when scheme in ["http", "https"] ->
        is_binary(host) and host != ""

      _ ->
        false
    end
  end

  def external_url?(_url), do: false

  ## Icons

  @doc """
  Renders a [Heroicon](https://heroicons.com), or one of the
  [Lucide](https://lucide.dev) icons that the application's stylesheet makes classes for:
  the package has none.

  Heroicons come in three styles: outline, solid, and mini. By default the
  outline style is used; solid, mini and micro may be applied by the `-solid`,
  `-mini` and `-micro` suffix. A Lucide icon is `lucide-<name>`, in one style.

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      <.icon name="lucide-git-merge" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  def icon(%{name: "lucide-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 180,
      transition:
        {"transition-all ease-out duration-[180ms]", "opacity-0 translate-y-1",
         "opacity-100 translate-y-0"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 120,
      transition:
        {"transition-all ease-in duration-[120ms]", "opacity-100 translate-y-0",
         "opacity-0 translate-y-1"}
    )
  end
end

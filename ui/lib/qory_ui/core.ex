defmodule QoryUI.Core do
  @moduledoc """
  The core components: the mark, messages, buttons, the theme choice and icons.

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
  A placeholder avatar: the first letter of a name. People are round, an organisation is
  square. It is decorative and hidden from screen readers: the name is always beside it.
  """
  attr :name, :string, required: true
  attr :kind, :string, default: "person", values: ~w(person self organisation)
  attr :size, :string, default: "sm", values: ~w(xs sm md lg)
  attr :class, :any, default: nil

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
        @kind == "organisation" && @size != "xs" && "rounded-field bg-neutral text-neutral-content"
      ]}>
        {String.first(@name)}
      </div>
    </span>
    """
  end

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

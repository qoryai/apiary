defmodule ApiaryWeb.CoreComponents do
  @moduledoc """
  Core UI components of the Qory console, beside those of the shared look
  (`QoryUI.Core`: buttons, messages, tooltips, icons; `QoryUI.Form`: fields; `QoryUI.Lists`:
  tables and menus).

  daisyUI 5 components with Qory's overrides and tokens from `ui/priv/css`:
  `border-line`, `text-muted`, `text-faint`, `bg-code`, the `*-soft` pairs, `shadow-xs`,
  `shadow-pop`, `shadow-modal`, and daisyUI's `rounded-selector`, `rounded-field`,
  `rounded-box`.
  """
  use Phoenix.Component
  use Gettext, backend: ApiaryWeb.Gettext

  import QoryUI.Core, except: [avatar: 1]
  import QoryUI.Field, only: [label: 1, hint: 1]
  import QoryUI.RichText

  alias ApiaryWeb.Format
  alias Phoenix.LiveView.JS

  ## Feedback

  @doc """
  The in-place confirmation after a link is emailed: log in and register.
  """
  attr :on_back, :string, default: nil, doc: "the event of the ghost button back to the form"
  slot :inner_block, required: true

  def check_your_email(assigns) do
    ~H"""
    <div id="check-your-email" class="grid gap-4" role="status">
      <.hex_tile icon="hero-envelope" />
      <div class="grid gap-1.5">
        <h1
          class="text-2xl/8 font-semibold tracking-[-0.025em] outline-none sm:text-3xl/9"
          tabindex="-1"
          phx-mounted={JS.focus()}
        >
          {gettext("Check your email")}
        </h1>
        <p class="text-sm/5 text-muted">{render_slot(@inner_block)}</p>
      </div>
      <.button :if={@on_back} variant="ghost" size="md" class="btn-block" phx-click={@on_back}>
        {gettext("Use a different email")}
      </.button>
    </div>
    """
  end

  @doc """
  Development only: where sent mail goes. One faint line under the form.
  """
  def dev_mailbox_note(assigns) do
    ~H"""
    <p :if={local_mail_adapter?()} class="text-center text-[12.5px]/[18px] text-faint">
      <.rich text={
        rich_gettext("Dev: sent mail is in the %{mailbox}.",
          mailbox:
            {:href, "/dev/mailbox", gettext("mailbox"),
             "underline decoration-line-field underline-offset-[3px] hover:text-base-content"}
        )
      } />
    </p>
    """
  end

  defp local_mail_adapter? do
    Application.get_env(:apiary, :dev_routes, false) &&
      Application.get_env(:apiary, Apiary.Mailer)[:adapter] == Swoosh.Adapters.Local
  end

  ## Buttons

  @doc """
  one_time_link/1 shows a link that works once, the one time it is shown: an invitation's,
  made without mail (`Apiary.Organisations.invite_member/3`,
  `Apiary.Organisations.renew_invitation/3`), or a password link
  (`Apiary.Accounts.build_password_link/3`), for the person who made it to copy and send
  to `for` themselves. It says so, shows the whole link with an icon Copy whose tooltip
  reads Copied once it is copied (`copy_button/1`, `done_tip`), and says until when the
  link works and that it is shown only now; then the `actions`, Done.

  Only the link's hash is stored, so the page that shows it holds it in its process
  alone, and shows it until the reader leaves: never in a path, a flash or a title, and
  nothing logs it (a log line that would carry such a link has its token replaced,
  `Apiary.SecretLogFilter`). It takes the focus as it shows, so a screen reader reads it.

      <.one_time_link id="invitation-link" url={url} expires_at={at} for="dana@example.com">
        <:actions><.button patch={people}>Done</.button></:actions>
      </.one_time_link>
  """
  attr :id, :string, required: true
  attr :url, :string, required: true, doc: "the whole link"
  attr :expires_at, DateTime, required: true, doc: "when the link stops working"
  attr :for, :string, required: true, doc: "the email address the link is for"

  attr :kind, :atom,
    default: :invitation,
    values: [:invitation, :password],
    doc:
      "what the link is: an invitation's, which works for its days, or a password link an instance admin made, which works for 24 hours"

  attr :class, :any, default: nil
  slot :actions, doc: "what follows the link: Done"

  def one_time_link(assigns) do
    ~H"""
    <div
      id={@id}
      class={["grid gap-3 outline-none", @class]}
      role="group"
      aria-labelledby={"#{@id}-sentence"}
      tabindex="-1"
      phx-mounted={JS.focus()}
    >
      <p id={"#{@id}-sentence"} class="text-[13px]/5">{one_time_sentence(@kind, @for)}</p>
      <div class="flex min-w-0 items-start gap-2 rounded-box border border-line bg-base-200 py-1.5 pr-1.5 pl-3">
        <code id={"#{@id}-url"} class="q-mono min-w-0 flex-1 py-0.5 text-[12.5px]/5 break-all">{@url}</code>
        <.copy_button id={"#{@id}-copy"} text={@url} icon_only done_tip />
      </div>
      <p id={"#{@id}-works"} class="text-[12.5px]/[18px] text-muted">
        {gettext("Works once, until %{time} (%{validity}). It is shown only now.",
          time: until(@expires_at),
          validity: one_time_validity(@kind)
        )}
      </p>
      <div :if={@actions != []} class="flex items-center gap-2">{render_slot(@actions)}</div>
    </div>
    """
  end

  defp one_time_sentence(:invitation, email),
    do: gettext("Copy this link and send it to %{email} yourself.", email: email)

  defp one_time_sentence(:password, email),
    do: gettext("Copy this password link and send it to %{email} yourself.", email: email)

  defp one_time_validity(:invitation) do
    days = Apiary.Organisations.Invitation.validity_days()
    ngettext("%{number} day", "%{number} days", days, number: Format.number(days))
  end

  defp one_time_validity(:password) do
    hours = div(Apiary.Accounts.UserToken.password_link_validity_in_minutes("password"), 60)
    ngettext("%{number} hour", "%{number} hours", hours, number: Format.number(hours))
  end

  # A date and a time, its year left out in the current one: "17 Oct, 14:05".
  defp until(at),
    do: Format.datetime(at, year: Format.local(at).year != Format.local(DateTime.utc_now()).year)

  ## Forms

  @doc """
  A new password and its confirmation, as a sign-up or a password page asks for them: two
  password fields of the form's `password` and `password_confirmation`, the first with
  a hint, each with the first of its errors once it is used.

  The server never writes a password back: each input is left to the browser
  (`phx-update="ignore"`) and drawn without a value, so a page re-rendered after a change
  or a refused submit keeps what was typed without sending it. A page that signs the
  person in once the form is accepted submits the same form to the log-in controller
  (`phx-trigger-action`), which posts the typed password as the browser holds it. The
  errors are drawn outside the inputs, and mark them as they come and go.

  ## Examples

      <.new_password_fields password={@form[:password]} confirmation={@form[:password_confirmation]} />
  """
  attr :password, Phoenix.HTML.FormField, required: true
  attr :confirmation, Phoenix.HTML.FormField, required: true
  attr :label, :string, default: nil, doc: "defaults to Password"
  attr :confirm_label, :string, default: nil, doc: "defaults to Confirm password"
  attr :hint, :string, default: nil, doc: "defaults to At least 12 characters."
  attr :size, :string, default: "sm", values: ~w(sm md), doc: "md (40 px) on auth pages"

  def new_password_fields(assigns) do
    ~H"""
    <.new_password_field
      field={@password}
      label={@label || gettext("Password")}
      hint={@hint || gettext("At least 12 characters.")}
      size={@size}
    />
    <.new_password_field
      field={@confirmation}
      label={@confirm_label || gettext("Confirm password")}
      size={@size}
    />
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :size, :string, required: true

  defp new_password_field(%{field: field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns =
      assigns
      |> assign(:id, field.id)
      |> assign(:name, field.name)
      |> assign(:error, errors |> Enum.take(1) |> Enum.map(&translate_error/1) |> List.first())

    ~H"""
    <fieldset class="fieldset">
      <.label for={@id}>{@label}</.label>
      <%!-- Never patched: the typed password is not echoed back by the server. --%>
      <div id={"#{@id}-field"} phx-update="ignore">
        <input
          type="password"
          name={@name}
          id={@id}
          class={["input", "input-#{@size}"]}
          autocomplete="new-password"
          spellcheck="false"
          required
          phx-debounce="blur"
          aria-describedby={@hint && "#{@id}-hint"}
        />
      </div>
      <.hint :if={@hint && !@error} id={"#{@id}-hint"}>{@hint}</.hint>
      <p
        :if={@error}
        id={"#{@id}-error"}
        class="flex items-center gap-1.5 text-[12.5px]/[18px] text-error"
        phx-mounted={
          JS.set_attribute({"aria-invalid", "true"}, to: "##{@id}")
          |> JS.set_attribute({"aria-describedby", "#{@id}-error"}, to: "##{@id}")
          |> JS.add_class("input-error", to: "##{@id}")
        }
        phx-remove={
          JS.remove_attribute("aria-invalid", to: "##{@id}")
          |> describe_by_hint(@id, @hint)
          |> JS.remove_class("input-error", to: "##{@id}")
        }
      >
        <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
        {@error}
      </p>
    </fieldset>
    """
  end

  # Once its error goes, a password field is described by its hint again, or by nothing.
  defp describe_by_hint(js, id, nil),
    do: JS.remove_attribute(js, "aria-describedby", to: "##{id}")

  defp describe_by_hint(js, id, _hint),
    do: JS.set_attribute(js, {"aria-describedby", "#{id}-hint"}, to: "##{id}")

  ## Layout blocks

  @doc """
  Renders a page header: a title, an optional one-line description and at most
  one primary and one default action.

      <.header>
        Machines
        <:subtitle>A machine is one computer that stays registered; a pool is one or more machines that use the pool's access key.</:subtitle>
        <:actions><.button variant="primary">New machine</.button></:actions>
      </.header>
  """
  attr :class, :any, default: nil
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={["flex flex-wrap items-start justify-between gap-4", @class]}>
      <div class="min-w-0 flex-1 basis-72">
        <h1 class="text-xl/7 font-semibold tracking-[-0.017em] outline-none" tabindex="-1">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="mt-0.5 max-w-[62ch] text-sm/5 text-muted">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div
        :if={@actions != []}
        class="flex flex-none items-center gap-2 max-[479px]:w-full max-[479px]:[&>.btn]:flex-1"
      >
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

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
    * "Former member", the words `ApiaryWeb.People` gives for a deleted account, is those
      words, with no letter and no tooltip;
    * nil is nothing.

      <.avatar email={@email} reader={@current_scope.user.email} size="xs" />
  """
  attr :name, :string, default: nil

  attr :email, :string,
    doc:
      "the address of the person it stands for in a line of text: an address draws the `<abbr>`, \"Former member\" draws those words, and nil draws nothing"

  attr :reader, :string, default: nil, doc: "with `email`: the reader's address"

  attr :in_link, :boolean,
    default: false,
    doc: "with `email`: inside a link, a button or a row that opens, so it is no tab stop"

  attr :kind, :string, default: "person", values: ~w(person self organisation pending)
  attr :size, :string, default: "sm", values: ~w(xs sm md lg)
  attr :class, :any, default: nil

  def avatar(%{email: email} = assigns) do
    if email == ApiaryWeb.People.former_member(),
      do: ~H"{@email}",
      else: QoryUI.Core.avatar(assigns)
  end

  def avatar(assigns), do: QoryUI.Core.avatar(assigns)

  ## Tables

  @doc """
  Runs a day as small bars, oldest first, the last one (today) in ink: a shape to read at
  a glance, not a chart to read values from; the numbers beside it say how many.
  """
  attr :values, :list, required: true
  attr :class, :any, default: nil

  attr :label, :string,
    default: nil,
    doc:
      "what the bars count, its accessible name and hover title; none hides it from screen readers"

  def sparkline(assigns) do
    max = Enum.max([1 | assigns.values])
    count = max(length(assigns.values), 1)

    bars =
      assigns.values
      |> Enum.with_index()
      |> Enum.map(fn {n, i} ->
        h = if n == 0, do: 1, else: max(2, round(n / max * 18))
        %{x: i * 6, h: h, today: i == count - 1, zero: n == 0}
      end)

    assigns = assign(assigns, bars: bars, width: count * 6 - 1)

    ~H"""
    <svg
      class={["q-spark", @class]}
      viewBox={"0 0 #{@width} 18"}
      preserveAspectRatio="none"
      role={@label && "img"}
      aria-label={@label}
      aria-hidden={is_nil(@label) && "true"}
    >
      <title :if={@label}>{@label}</title>
      <rect
        :for={bar <- @bars}
        x={bar.x}
        y={18 - bar.h}
        width="5"
        height={bar.h}
        class={[bar.today && "q-spark-today", bar.zero && "q-spark-zero"]}
      />
    </svg>
    """
  end

  ## List controls

  @doc """
  A list's search: one field, sent as the reader types (`change`, 200 ms after they stop)
  and on Enter. Its value lives in the page's URL, which the page patches. `live={false}`
  sends it on Enter only, for a query whose words are read as a whole (qualifiers such as
  `state:failed`, which the page turns into filters).

  `suggest` makes the field a combobox (the ARIA list autocomplete, manual selection): the
  form sends `suggest` 150 ms after the reader stops typing, and the page answers with
  `suggestions`, `%{value:, label:, detail:}` each, at most a handful, listed under the
  field as options of the listbox `<id>-hosts`, and `status`, what a screen reader is told
  of them. An option shows its `label`, else its `value`; the value is what is chosen.
  The `HostSuggest` hook moves among them with ↑ and ↓; Enter or a click puts the chosen
  one in place of the word being typed, as `host:<value>`, and sends the query; Escape,
  Tab and leaving the field close the list.
  """
  attr :id, :string, required: true
  attr :name, :string, default: "q"
  attr :value, :string, default: nil
  attr :label, :string, required: true
  attr :placeholder, :string, default: nil
  attr :change, :string, default: "search", doc: "the event the form sends"
  attr :live, :boolean, default: true
  attr :class, :any, default: nil
  attr :suggest, :string, default: nil, doc: "the event that asks for suggestions; nil for none"

  attr :suggestions, :list,
    default: [],
    doc: "`%{value:, label:, detail:}` each, as the page answered; `label` is optional"

  attr :suggestions_label, :string, default: nil, doc: "the listbox's accessible name"
  attr :status, :string, default: nil, doc: "what the answer is, for a screen reader"

  def host_search(assigns) do
    ~H"""
    <form
      id={@id}
      class={["q-find", @suggest && "q-find-suggest", @class]}
      role="search"
      phx-change={(@live && @change) || @suggest}
      phx-submit={@change}
      phx-hook={@suggest && "HostSuggest"}
      data-suggest={@suggest}
      novalidate
    >
      <label>
        <.icon name="hero-magnifying-glass" class="q-find-i size-4" />
        <span class="sr-only">{@label}</span>
        <input
          id={"#{@id}-input"}
          type="search"
          name={@name}
          value={@value}
          placeholder={@placeholder || @label}
          autocomplete="off"
          spellcheck="false"
          phx-debounce={(@live && "200") || (@suggest && "150")}
          enterkeyhint="search"
          class="input input-sm"
          role={@suggest && "combobox"}
          aria-autocomplete={@suggest && "list"}
          aria-controls={@suggest && "#{@id}-hosts"}
          aria-expanded={@suggest && to_string(@suggestions != [])}
        />
      </label>
      <ul
        :if={@suggest}
        id={"#{@id}-hosts"}
        class="q-suggest"
        role="listbox"
        aria-label={@suggestions_label}
        hidden={@suggestions == []}
      >
        <li
          :for={{suggestion, i} <- Enum.with_index(@suggestions)}
          id={"#{@id}-host-#{i}"}
          role="option"
          aria-selected="false"
          data-value={suggestion.value}
        >
          <span class="q-suggest-v"><bdi>{suggestion[:label] || suggestion.value}</bdi></span>
          <span :if={suggestion[:detail]} class="q-suggest-d">{suggestion.detail}</span>
        </li>
      </ul>
      <p :if={@suggest} id={"#{@id}-status"} class="sr-only" role="status">{@status}</p>
    </form>
    """
  end

  ## Time

  @doc """
  A timestamp as people say it, up to seven days back ("2 minutes ago",
  "Yesterday, 17:20"), then the date (`ApiaryWeb.Format.time_ago/3`). The full time with
  its zone is in the `title`. With `case={:inline}`, it is the form for a time that follows
  other words in a sentence: "just now", "yesterday, 17:20".
  """
  attr :at, :any, required: true

  attr :case, :atom,
    default: :start,
    values: [:start, :inline],
    doc: "`:inline` for a time that follows other words in a sentence"

  attr :class, :any, default: nil

  def time_ago(assigns) do
    ~H"""
    <time
      datetime={DateTime.to_iso8601(@at)}
      title={Format.datetime(@at, zone: true)}
      class={@class}
    >
      {Format.time_ago(@at, DateTime.utc_now(), case: @case)}
    </time>
    """
  end

  ## JS Commands

  @doc """
  Translates a changeset's error message, in the `errors` Gettext domain, its count with the
  language's separators: "should be at most 4,096 character(s)".
  """
  @spec translate_error({String.t(), keyword}) :: String.t()
  def translate_error({msg, opts}) do
    # The message is marked where it is written (`dgettext_noop("errors", ...)`), by the
    # core or by the edition, and only its text reaches the form: it is looked up in the
    # core's catalogues, then in the edition's.
    backends = ApiaryWeb.Gettext.Backends.all()

    if count = opts[:count] do
      bindings = Keyword.put(opts, :format_count, true)
      ApiaryWeb.Gettext.Backends.dngettext(backends, "errors", msg, msg, count, bindings)
    else
      ApiaryWeb.Gettext.Backends.dgettext(backends, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end

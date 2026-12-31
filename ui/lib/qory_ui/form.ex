defmodule QoryUI.Form do
  @moduledoc """
  The parts of a form: `input/1` for every type of field, `switch/1`, and the form's foot,
  `save/1`. A form on a separate page stands in `QoryUI.Page.page_form/1`.

  A field's errors are shown as `Ecto.Changeset` gives them, `{message, options}`, with the
  options put into the message. An application that translates its errors names its function:

      config :qory_ui, translate_error: {MyAppWeb.CoreComponents, :translate_error}
  """
  use Phoenix.Component
  use Gettext, backend: QoryUI.Gettext

  import QoryUI.Core
  import QoryUI.Field

  alias Phoenix.LiveView.JS

  @doc """
  Renders an input with label, hint and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument, which is used to
  retrieve the input name, id, and values. Otherwise all attributes may be
  passed explicitly. Fields carry no margin: the form's `grid gap-4` spaces them.

  ## Examples

      <.input field={@form[:email]} type="email" label="Email" />
      <.input field={@form[:level]} type="select" options={[Owner: "owner"]} />
      <.input field={@form[:kind]} type="radio" label="Create" options={[{"An organisation", "organisation"}]} />
      <.input field={@form[:slug]} type="text" label="Address" prefix="qory.example/acme/" />

  A `radio` input is a group: its label is the group's legend, and each of `options`, a
  `{label, value}`, one choice. A choice given as `{label, value, line}` is a card, with
  its line under its label. A text input with a `prefix` shows it in mono before the
  value, as one field: the path a slug completes.

  A `choice` input is a select whose options each have a title and a subtitle: a button
  that shows the chosen option and opens its options in place under it, as a group of
  radios named like the field, so the form sends it as it sends a select. Each of
  `options` is a map, `%{value: value, title: title}`, with these optional keys:

    * `subtitle`: a line under the title;
    * `mono: :title` or `mono: :subtitle`: that part in mono, such as a model's id;
    * `keep: true`: the option shows whatever the search, such as "Another model";
    * `disabled: true`: the option shows but cannot be chosen, such as "Reading…" while
      a list loads; the arrow keys pass over it.

  `options` may also hold groups, `{heading, [option]}`, such as models per provider:
  each heading shows above its options, an empty group's too, and the radios stay one
  group for the field. A search hides a heading none of whose options match.

  Above eight options, or with `search`, a box above the options narrows them by title and
  subtitle in the browser (the `Choice` hook). The box has no name, so the form never
  sends it.

      <.input
        field={@form[:domain]}
        type="choice"
        label="Type"
        prompt="Choose a type"
        options={[%{value: "software", title: "Software", subtitle: "For work on code."}]}
      />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :optional, :boolean, default: false, doc: "appends (optional) to the label"
  attr :hint, :string, default: nil, doc: "a short helper line under the input"

  attr :prefix, :string,
    default: nil,
    doc: "what the value follows, in mono before a text input: the path a slug completes"

  attr :value, :any
  attr :size, :string, default: "sm", values: ~w(sm md), doc: "md (40 px) on auth pages"

  attr :debounce, :any,
    default: "blur",
    doc: "errors show after blur, not while typing; nil for none (`draft_change/1`)"

  attr :type, :string,
    default: "text",
    values: ~w(checkbox choice color date datetime-local email file month number password
               radio search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []

  attr :invalid, :boolean,
    default: false,
    doc: """
    with true, a select or a choice gets the red border of an error and `aria-invalid`;
    other types ignore it. Pass the id of the line of why in `aria-describedby`.
    """

  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select and choice inputs"

  attr :options, :list,
    doc:
      "the options to pass to Phoenix.HTML.Form.options_for_select/2; a choice's maps or groups"

  attr :search, :boolean,
    default: nil,
    doc: "a choice's search box; nil shows it above eight options"

  attr :search_label, :string,
    default: nil,
    doc: "the name of a choice's search box; nil says Find a <label>"

  attr :found, :string,
    default: nil,
    doc: """
    what a choice's search says it shows, with `%{shown}` and `%{total}` left in for the
    browser to fill, such as `gettext("%{shown} of %{total} models", shown: "%{shown}",
    total: "%{total}")`; nil says "%{shown} of %{total} options"
    """

  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "extra classes for the input element"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step spellcheck)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors =
      if Phoenix.Component.used_input?(field) or submitted_group?(assigns, field),
        do: field.errors,
        else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="grid gap-1.5">
      <label
        for={@id}
        class="inline-flex w-fit cursor-pointer items-center gap-2 text-[13.5px]/5 max-md:min-h-10 has-[:disabled]:cursor-not-allowed has-[:disabled]:opacity-50"
      >
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          class={["checkbox checkbox-sm checkbox-primary", @class]}
          {@rest}
        />
        {@label}
      </label>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <fieldset class="fieldset">
      <.label :if={@label} for={@id} optional={@optional}>{@label}</.label>
      <select
        id={@id}
        name={@name}
        class={["select", "select-#{@size}", (@errors != [] or @invalid) && "select-error", @class]}
        multiple={@multiple}
        aria-invalid={(@errors != [] or @invalid) && "true"}
        aria-describedby={describedby(@id, @errors, @hint, @rest)}
        {without_describedby(@rest)}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
      <.hint :if={@hint && @errors == []} id={"#{@id}-hint"}>{@hint}</.hint>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </fieldset>
    """
  end

  def input(%{type: "radio"} = assigns) do
    ~H"""
    <fieldset
      id={@id}
      class="fieldset"
      aria-invalid={@errors != [] && "true"}
      aria-describedby={describedby(@id, @errors, @hint)}
    >
      <legend :if={@label} class="mb-1 text-[13px]/[18px] font-medium">{@label}</legend>
      <label
        :for={{option, index} <- Enum.with_index(@options)}
        for={"#{@id}-#{index}"}
        class={
          if tuple_size(option) == 3,
            do: "q-choice",
            else:
              "inline-flex w-fit cursor-pointer items-center gap-2 text-[13.5px]/5 max-md:min-h-10"
        }
      >
        <input
          type="radio"
          id={"#{@id}-#{index}"}
          name={@name}
          value={elem(option, 1)}
          checked={to_string(@value) == to_string(elem(option, 1))}
          class={["radio radio-sm radio-primary", @class]}
          aria-describedby={tuple_size(option) == 3 && "#{@id}-#{index}-line"}
          {@rest}
        />
        <span :if={tuple_size(option) == 3} class="q-choice-h">{elem(option, 0)}</span>
        <span :if={tuple_size(option) == 3} id={"#{@id}-#{index}-line"} class="q-choice-p">
          {elem(option, 2)}
        </span>
        <span :if={tuple_size(option) == 2}>{elem(option, 0)}</span>
      </label>
      <.hint :if={@hint && @errors == []} id={"#{@id}-hint"}>{@hint}</.hint>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </fieldset>
    """
  end

  # A choice: the button shows the chosen option, and its panel the options as radios. The
  # `Choice` hook opens and closes the panel and narrows it. A patch leaves the attributes
  # the hook sets as they are (`JS.ignore_attributes`), so the patch after each arrow key's
  # change keeps the panel open and narrowed.
  def input(%{type: "choice"} = assigns) do
    groups = choice_groups(assigns.options)
    options = Enum.flat_map(groups, fn {_heading, _group, indexed} -> indexed end)

    assigns =
      assigns
      |> assign(:groups, groups)
      |> assign(
        :chosen,
        Enum.find_value(options, fn {option, _index} ->
          choice_chosen?(option, assigns.value) && option
        end)
      )
      |> assign(
        :search?,
        if(is_nil(assigns.search), do: length(options) > 8, else: assigns.search)
      )
      |> assign(:radio_rest, assigns.rest |> without_describedby() |> Map.delete(:disabled))
      |> assign(
        :search_name,
        assigns.search_label ||
          gettext("Find a %{filter}", filter: String.downcase(assigns.label || ""))
      )

    ~H"""
    <fieldset
      id={"#{@id}-choice"}
      class="fieldset q-pick"
      phx-hook="Choice"
      data-found={
        @found ||
          gettext("%{shown} of %{total} options", shown: "%{shown}", total: "%{total}")
      }
      data-none={gettext("No option matches. Clear the search to see every option.")}
    >
      <legend :if={@label} id={"#{@id}-label"} class="mb-1 text-[13px]/[18px] font-medium">
        {@label}
        <span :if={@optional} class="font-normal text-faint">{gettext("(optional)")}</span>
      </legend>
      <button
        type="button"
        id={@id}
        class={[
          "q-pick-btn",
          "q-pick-#{@size}",
          !@chosen && "is-prompt",
          (@errors != [] or @invalid) && "q-pick-error",
          @class
        ]}
        aria-expanded="false"
        aria-controls={"#{@id}-panel"}
        aria-labelledby={if @label, do: "#{@id}-label #{@id}-shown", else: "#{@id}-shown"}
        aria-invalid={(@errors != [] or @invalid) && "true"}
        aria-describedby={describedby(@id, @errors, @hint, @rest)}
        disabled={@rest[:disabled]}
        phx-mounted={JS.ignore_attributes(["aria-expanded"])}
      >
        <span id={"#{@id}-shown"} class="q-pick-text">
          <span class={["q-pick-t", @chosen && @chosen[:mono] == :title && "mono"]}>
            {if @chosen, do: @chosen.title, else: @prompt}
          </span>
          <span
            :if={@chosen && @chosen[:subtitle]}
            class={["q-pick-s", @chosen[:mono] == :subtitle && "mono"]}
          >
            {@chosen.subtitle}
          </span>
        </span>
      </button>
      <div
        id={"#{@id}-panel"}
        class="q-pick-panel"
        hidden
        phx-mounted={JS.ignore_attributes(["hidden"])}
      >
        <div :if={@search?} id={"#{@id}-find"} class="q-pick-find" phx-update="ignore">
          <label>
            <.icon name="hero-magnifying-glass" class="q-pick-find-i size-4" />
            <input
              id={"#{@id}-search"}
              type="search"
              class="input input-sm"
              placeholder={@search_name}
              aria-label={@search_name}
              aria-controls={"#{@id}-options"}
              autocomplete="off"
            />
          </label>
          <p id={"#{@id}-status"} class="q-pick-status" role="status"></p>
        </div>
        <div
          id={"#{@id}-options"}
          class="q-pick-options"
          role="radiogroup"
          aria-labelledby={@label && "#{@id}-label"}
        >
          <div :for={{heading, group, indexed} <- @groups} class="q-pick-grp">
            <p
              :if={heading}
              id={"#{@id}-g#{group}"}
              class="q-pick-group"
              phx-mounted={JS.ignore_attributes(["hidden"])}
            >
              {heading}
            </p>
            <label
              :for={{option, index} <- indexed}
              for={"#{@id}-#{index}"}
              class="q-pick-opt"
              data-keep={option[:keep] && "true"}
              phx-mounted={JS.ignore_attributes(["hidden"])}
            >
              <input
                type="radio"
                id={"#{@id}-#{index}"}
                name={@name}
                value={option.value}
                checked={choice_chosen?(option, @value)}
                disabled={option[:disabled] || @rest[:disabled]}
                class="q-pick-radio"
                aria-describedby={
                  choice_describedby([
                    heading && "#{@id}-g#{group}",
                    option[:subtitle] && "#{@id}-#{index}-s"
                  ])
                }
                {@radio_rest}
              />
              <.icon name="hero-check-micro" class="q-pick-ck size-4" />
              <span class="q-pick-text">
                <span class={["q-pick-t", option[:mono] == :title && "mono"]}>{option.title}</span>
                <span
                  :if={option[:subtitle]}
                  id={"#{@id}-#{index}-s"}
                  class={["q-pick-s", option[:mono] == :subtitle && "mono"]}
                >
                  {option.subtitle}
                </span>
              </span>
            </label>
          </div>
        </div>
      </div>
      <.hint :if={@hint && @errors == []} id={"#{@id}-hint"}>{@hint}</.hint>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </fieldset>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <fieldset class="fieldset">
      <.label :if={@label} for={@id} optional={@optional}>{@label}</.label>
      <textarea
        id={@id}
        name={@name}
        class={["textarea textarea-sm", @errors != [] && "input-error", @class]}
        phx-debounce={@debounce}
        aria-invalid={@errors != [] && "true"}
        aria-describedby={describedby(@id, @errors, @hint, @rest)}
        {without_describedby(@rest)}
      >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      <.hint :if={@hint && @errors == []} id={"#{@id}-hint"}>{@hint}</.hint>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </fieldset>
    """
  end

  # A text input with a prefix: the prefix in mono before it, as one field, the prefix
  # read with the value by whoever hears the field.
  def input(%{prefix: prefix} = assigns) when is_binary(prefix) do
    ~H"""
    <fieldset class="fieldset">
      <.label :if={@label} for={@id} optional={@optional}>{@label}</.label>
      <div class="q-input-prefix">
        <span id={"#{@id}-prefix"}>{@prefix}</span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={["input", "input-#{@size}", @errors != [] && "input-error", @class]}
          phx-debounce={@debounce}
          aria-invalid={@errors != [] && "true"}
          aria-describedby={
            Enum.join(
              ["#{@id}-prefix", describedby(@id, @errors, @hint, @rest)] |> Enum.reject(&is_nil/1),
              " "
            )
          }
          {without_describedby(@rest)}
        />
      </div>
      <.hint :if={@hint && @errors == []} id={"#{@id}-hint"}>{@hint}</.hint>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </fieldset>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <fieldset class="fieldset">
      <.label :if={@label} for={@id} optional={@optional}>{@label}</.label>
      <input
        type={@type}
        name={@name}
        id={@id}
        value={Phoenix.HTML.Form.normalize_value(@type, @value)}
        class={["input", "input-#{@size}", @errors != [] && "input-error", @class]}
        phx-debounce={@debounce}
        aria-invalid={@errors != [] && "true"}
        aria-describedby={describedby(@id, @errors, @hint, @rest)}
        {without_describedby(@rest)}
      />
      <.hint :if={@hint && @errors == []} id={"#{@id}-hint"}>{@hint}</.hint>
      <.error :for={{msg, i} <- Enum.with_index(@errors)} id={error_id(@id, i)}>{msg}</.error>
    </fieldset>
    """
  end

  @doc """
  The `phx-change` of a form whose text enables its button: sends `event`, then sets a
  pause of 300 ms on the text field with the focus. A field with no `phx-debounce` so sends
  its first character at once, which enables the button, and the next ones together after
  the pause; `phx-blur={JS.remove_attribute("phx-debounce")}` on the field removes the
  pause. The browser sets the pause, since a pause in the server's reply comes too late
  while the person types faster than the server replies. An `input/1` takes
  `debounce={nil}` for no `phx-debounce`: use it only where a change shows no error.
  """
  def draft_change(event) when is_binary(event) do
    event
    |> JS.push()
    |> JS.set_attribute({"phx-debounce", "300"},
      to: "textarea:focus, input[type=text]:focus"
    )
  end

  # A radio group none of whose choices is picked sends nothing, so it is never a used
  # input: once its form is submitted, its errors show all the same. A choice is one.
  defp submitted_group?(%{type: type}, %{form: %{source: %{action: action}}})
       when type in ["radio", "choice"],
       do: action in [:insert, :update]

  defp submitted_group?(_assigns, _field), do: false

  # A choice's options as groups, each `{heading, group index, [{option, index}]}`: a
  # `{heading, options}` is a group, and options outside one form a group with no heading.
  # The index runs on across the groups, so each radio's id is unique in the field.
  defp choice_groups(options) do
    options
    |> Enum.chunk_by(&is_tuple/1)
    |> Enum.flat_map(fn
      [{_heading, _options} | _] = groups -> groups
      options -> [{nil, options}]
    end)
    |> Enum.with_index()
    |> Enum.map_reduce(0, fn {{heading, options}, group}, next ->
      {{heading, group, Enum.with_index(options, next)}, next + length(options)}
    end)
    |> elem(0)
  end

  # A disabled option is never the chosen one, and no value chooses none: Reading…, whose
  # value is "", is not chosen while the field is blank.
  defp choice_chosen?(option, value),
    do: !option[:disabled] && !is_nil(value) && to_string(option.value) == to_string(value)

  # A choice's radio is described by its group's heading, then its subtitle.
  defp choice_describedby(ids) do
    case Enum.filter(ids, & &1) do
      [] -> nil
      ids -> Enum.join(ids, " ")
    end
  end

  # What describes a field: its errors, else its hint, then whatever the page describes it
  # by too (an `aria-describedby` given to `input/1`, such as a hint the page draws
  # itself), so that neither hides the other.
  defp describedby(id, errors, hint, rest) do
    case Enum.reject([describedby(id, errors, hint), rest[:"aria-describedby"]], &blank?/1) do
      [] -> nil
      ids -> Enum.join(ids, " ")
    end
  end

  defp describedby(id, [_ | _] = errors, _hint),
    do: errors |> Enum.with_index() |> Enum.map_join(" ", fn {_, i} -> error_id(id, i) end)

  defp describedby(id, [], hint) when is_binary(hint), do: "#{id}-hint"

  defp describedby(_id, _errors, _hint), do: nil

  defp blank?(ids), do: ids in [nil, false, ""]

  # The attributes given to `input/1` but the description, which `describedby/4` merges.
  defp without_describedby(rest), do: Map.delete(rest, :"aria-describedby")

  # A field may have more than one error, each of them a line with an id: the first is the
  # field's `-error`, as a test or a script looks for it.
  defp error_id(id, 0), do: "#{id}-error"

  defp error_id(id, i), do: "#{id}-error-#{i + 1}"

  @doc """
  A setting that is on or off and takes effect at once, without a Save: a
  `role="switch"` button with `aria-checked`, its label beside it (a `<label>`, which
  clicking also turns it), and one muted sentence under them as its description. A page
  turns it with `phx-click`; a switch whose state a script keeps, such as a reading
  preference of the browser, ignores `aria-checked` across patches
  (`phx-mounted={JS.ignore_attributes(["aria-checked"])}`), as the theme menu does.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :checked, :boolean, default: false
  attr :disabled, :boolean, default: false
  attr :rest, :global, include: ~w(phx-click phx-mounted phx-value-id)
  slot :inner_block, doc: "the description"

  def switch(assigns) do
    ~H"""
    <div class="q-toggle-line">
      <button
        id={@id}
        type="button"
        role="switch"
        class="q-toggle"
        aria-checked={to_string(@checked)}
        aria-describedby={@inner_block != [] && "#{@id}-description"}
        disabled={@disabled}
        {@rest}
      ></button>
      <label for={@id} class="q-toggle-label">{@label}</label>
      <p :if={@inner_block != []} id={"#{@id}-description"} class="q-toggle-description">
        {render_slot(@inner_block)}
      </p>
    </div>
    """
  end

  # An error's words: the application's (`:translate_error`), else the message with its options.
  defp translate_error({message, options} = error) do
    case Application.get_env(:qory_ui, :translate_error) do
      {module, function} ->
        apply(module, function, [error])

      nil ->
        Enum.reduce(options, message, fn {key, value}, message ->
          String.replace(message, "%{#{key}}", fn _ -> to_string(value) end)
        end)
    end
  end

  @doc """
  The foot of a form: its button, and beside it one muted line (`note`) of who may change
  it or what happens once it is saved.

  On a separate page that creates or changes one thing, Cancel follows the button: a link
  back to the list the page was opened from (`cancel`), by `patch` within the list's
  LiveView and by `navigate` from another (`QoryUI.Page.page_form_foot/1`).
  """
  attr :id, :string, default: nil
  attr :cancel, :string, default: nil, doc: "where Cancel leads back to"

  attr :cancel_by, :string,
    default: "patch",
    values: ~w(patch navigate href),
    doc: "how Cancel leads back: `href` loads the page afresh"

  slot :inner_block, required: true, doc: "the button"
  slot :note, doc: "the muted line"

  def save(assigns) do
    ~H"""
    <div id={@id} class="q-save">
      {render_slot(@inner_block)}
      <.button
        :if={@cancel && @cancel_by == "patch"}
        id={@id && "#{@id}-cancel"}
        patch={@cancel}
      >
        {gettext("Cancel")}
      </.button>
      <.button
        :if={@cancel && @cancel_by == "navigate"}
        id={@id && "#{@id}-cancel"}
        navigate={@cancel}
      >
        {gettext("Cancel")}
      </.button>
      <.button :if={@cancel && @cancel_by == "href"} id={@id && "#{@id}-cancel"} href={@cancel}>
        {gettext("Cancel")}
      </.button>
      <span :if={@note != []}>{render_slot(@note)}</span>
    </div>
    """
  end
end

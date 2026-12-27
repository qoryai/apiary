defmodule ApiaryWeb.ModelKeyComponents do
  # The settings and the state of a model key, a value of a model provider's secret
  # (`Apiary.ModelKeys`), as the list of model provider keys, New model provider key and
  # Edit key (`ApiaryWeb.ProviderLive.Index`, `ApiaryWeb.ProviderLive.Key`) and the workspace's
  # Secrets page (`ApiaryWeb.SecretLive.Index`) show them:
  #
  #   * `settings_fields/1`: Resets, a weekly day, time and time zone, Pause for, a
  #     number and a unit, and, for a provider with limit windows, Use up to, a
  #     percentage, each optional, with their hints and their errors;
  #   * `params/3` the fields of a key's settings, `read_settings/2` the settings of what
  #     a form sent, and `errors/1` the errors of a settings changeset, by field group;
  #   * `state/4` the state of a key from its states, in words;
  #   * `login/2` and `login_line/1` the sign-in of a key of a provider whose keys are
  #     logins (`Apiary.ModelKeys.Login`), in words;
  #   * `workspace_names/2` and `workspaces_words/1` the workspaces a key serves, in the
  #     words of the list of keys, and `workspaces_field/1` the field that chooses them.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.Accounts.Scope
  alias Apiary.Connections.Connection
  alias Apiary.Kinds.{Provider, Providers}
  alias Apiary.ModelKeys
  alias Apiary.ModelKeys.{Login, Rejection, Setting, State}
  alias ApiaryWeb.UserLive.Settings, as: UserSettings

  @fields ~w(reset_day reset_time reset_zone pause_number pause_unit use_up_to)
  @units %{"minutes" => 60, "hours" => 3600, "days" => 86_400}
  @reset_fields [:reset_weekday, :reset_time, :reset_time_zone]

  @doc """
  workspace_names/2 is `:all`, or the names of the workspaces the provider reaches, sorted
  by name; `names` maps the organisation's workspace ids to their names.
  """
  @spec workspace_names(Connection.t(), %{Ecto.UUID.t() => String.t()}) :: :all | [String.t()]
  def workspace_names(%Connection{applies_to: "all"}, _names), do: :all

  def workspace_names(%Connection{} = provider, names) do
    provider
    |> Apiary.Connections.workspace_ids_of()
    |> Enum.flat_map(&List.wrap(Map.get(names, &1)))
    |> Enum.sort_by(&String.downcase/1)
  end

  @doc """
  workspaces_words/1 is the workspaces of `workspace_names/2` in words: "Every workspace",
  one to three names, or the first two and "and 3 more".
  """
  @spec workspaces_words(:all | [String.t()]) :: String.t()
  def workspaces_words(:all), do: gettext("Every workspace")
  def workspaces_words(names) when length(names) <= 3, do: Enum.join(names, ", ")

  def workspaces_words([first, second | rest]),
    do:
      ngettext("%{names} and %{number} more", "%{names} and %{number} more", length(rest),
        names: first <> ", " <> second,
        number: Format.number(length(rest))
      )

  @doc "The names of the fields `settings_fields/1` sends."
  @spec fields() :: [String.t()]
  def fields, do: @fields

  @doc """
  Workspaces, as New model provider key and Edit key show it: every workspace of the
  organisation, or only those ticked, a checkbox per workspace under the second choice.
  While every workspace is chosen, the ticks are kept in hidden fields. For a person who
  does not reach every workspace (`Apiary.Access.reaches_every_workspace_in?/1`), it is the
  checkboxes alone, and on Edit key of a key of every workspace (`every_workspace`) the
  words alone, which keep it one.
  The fields are the form's `reach` and `workspace_ids`, and the errors those on
  `workspaces`; its elements' ids start with `id`. `workspaces` is those of
  `reached/1`.
  """
  attr :id, :string, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :workspaces, :list, required: true
  attr :scope, Scope, required: true
  attr :every_workspace, :boolean, default: false, doc: "whether the key serves every workspace"

  def workspaces_field(assigns) do
    every? = Apiary.Access.reaches_every_workspace_in?(assigns.scope)

    assigns =
      assign(assigns,
        every?: every?,
        organisation: assigns.scope.organisation.name,
        only: if(every?, do: assigns.form[:reach].value != "all", else: !assigns.every_workspace),
        ticked: List.wrap(assigns.form[:workspace_ids].value),
        errors: Enum.map(assigns.form[:workspaces].errors, &translate_error/1)
      )

    ~H"""
    <fieldset
      id={"#{@id}-workspaces"}
      class="fieldset"
      aria-invalid={@errors != [] && "true"}
      aria-describedby={@errors != [] && "#{@id}-workspaces-error"}
    >
      <legend class="mb-1 text-[13px]/[18px] font-medium">{gettext("Workspaces")}</legend>
      <input type="hidden" name={@form[:workspace_ids].name <> "[]"} value="" />
      <input
        :if={!@every?}
        type="hidden"
        name={@form[:reach].name}
        value={if @only, do: "selected", else: "all"}
      />
      <p :if={!@every? and !@only} id={"#{@id}-reach-every"} class="text-[13.5px]/5">
        {gettext("Every workspace in %{organisation}", organisation: @organisation)}
      </p>
      <label
        :if={@every?}
        for={"#{@id}-reach-all"}
        class="inline-flex w-fit cursor-pointer items-center gap-2 text-[13.5px]/5 max-md:min-h-10"
      >
        <input
          type="radio"
          id={"#{@id}-reach-all"}
          name={@form[:reach].name}
          value="all"
          checked={!@only}
          class="radio radio-sm radio-primary"
        />
        {gettext("Every workspace in %{organisation}", organisation: @organisation)}
      </label>
      <label
        :if={@every?}
        for={"#{@id}-reach-selected"}
        class="inline-flex w-fit cursor-pointer items-center gap-2 text-[13.5px]/5 max-md:min-h-10"
      >
        <input
          type="radio"
          id={"#{@id}-reach-selected"}
          name={@form[:reach].name}
          value="selected"
          checked={@only}
          class="radio radio-sm radio-primary"
        />
        {gettext("Only these workspaces")}
      </label>
      <div :if={@only} id={"#{@id}-workspace-list"} class={["grid gap-1", @every? && "pl-6"]}>
        <label
          :for={workspace <- @workspaces}
          for={"#{@id}-workspace-#{workspace.id}"}
          class="inline-flex w-fit cursor-pointer items-center gap-2 text-[13.5px]/5 max-md:min-h-10"
        >
          <input
            type="checkbox"
            id={"#{@id}-workspace-#{workspace.id}"}
            name={@form[:workspace_ids].name <> "[]"}
            value={workspace.id}
            checked={workspace.id in @ticked}
            class="checkbox checkbox-sm checkbox-primary"
          />
          {workspace.name}
        </label>
      </div>
      <input
        :for={id <- @ticked}
        :if={!@only}
        type="hidden"
        name={@form[:workspace_ids].name <> "[]"}
        value={id}
      />
      <p
        :for={msg <- @errors}
        id={"#{@id}-workspaces-error"}
        class="flex items-center gap-1.5 text-[12.5px]/[18px] text-error"
      >
        <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
        {msg}
      </p>
    </fieldset>
    """
  end

  @doc """
  reached/1 is the workspaces of the scope's organisation in use that the scope's person
  reaches (`Apiary.Organisations.workspace_scopes/1`), by name: `workspaces_field/1`'s.
  """
  @spec reached(Scope.t()) :: [%Apiary.Organisations.Workspace{}]
  def reached(%Scope{} = scope) do
    reached = Apiary.Organisations.workspace_scopes(scope)
    Enum.filter(Apiary.Organisations.list_workspaces(scope), &is_map_key(reached, &1.id))
  end

  @doc """
  Whether the keys of `provider` are a subscription's: its catalogue entry's API `auth`
  has `oauth: true`, as `Apiary.ModelKeys.default_pause_seconds/1` reads it.
  """
  @spec subscription?(Connection.t()) :: boolean
  def subscription?(%Connection{provider_kind: kind}) do
    case Providers.fetch(kind) do
      {:ok, %Provider{apis: apis}} -> Enum.any?(apis, &(get_in(&1, ["auth", "oauth"]) == true))
      :error -> false
    end
  end

  @doc """
  The fields of the settings `setting` (nil for none), as a form shows them: the time
  zone the scope's reader's where the key has no reset, the unit of Pause for the
  largest that the setting's seconds are a whole number of, else hours for a
  subscription and minutes for an API key, and Use up to empty where the key has none.
  """
  @spec params(Setting.t() | nil, Scope.t(), boolean) :: map
  def params(setting, %Scope{} = scope, subscription) do
    reset =
      if Setting.reset?(setting),
        do: %{
          "reset_day" => Integer.to_string(setting.reset_weekday),
          "reset_time" => Calendar.strftime(setting.reset_time, "%H:%M"),
          "reset_zone" => setting.reset_time_zone
        },
        else: %{"reset_day" => "", "reset_time" => "", "reset_zone" => Scope.time_zone(scope)}

    reset
    |> Map.merge(pause_params(setting, subscription))
    |> Map.put("use_up_to", use_up_to_param(setting))
  end

  defp use_up_to_param(%Setting{use_up_to_percent: percent}) when is_integer(percent),
    do: Integer.to_string(percent)

  defp use_up_to_param(_setting), do: ""

  defp pause_params(%Setting{pause_seconds: seconds}, _subscription) when is_integer(seconds) do
    case Enum.find([{"days", 86_400}, {"hours", 3600}], fn {_u, n} -> rem(seconds, n) == 0 end) do
      {unit, n} -> %{"pause_number" => Integer.to_string(div(seconds, n)), "pause_unit" => unit}
      nil -> %{"pause_number" => Integer.to_string(div(seconds, 60)), "pause_unit" => "minutes"}
    end
  end

  defp pause_params(_setting, subscription),
    do: %{"pause_number" => "", "pause_unit" => if(subscription, do: "hours", else: "minutes")}

  @doc """
  The settings that the fields `params` stand for (`Apiary.ModelKeys.Setting`), and the
  errors of what cannot be read: `{attrs, errors}`, `errors` as `errors/1` has them. A
  reset with neither a day nor a time is none, whatever the time zone, which is chosen
  from the start. A Pause for with no number is none; one with a number that is not a
  whole one, or with a unit not offered, is an error. A Use up to with no number is none;
  one that is not a whole number is an error.
  """
  @spec attrs(map) :: {map, map}
  def attrs(%{} = params) do
    day = field(params, "reset_day")
    time = field(params, "reset_time")

    reset =
      if day == "" and time == "",
        do: %{"reset_weekday" => nil, "reset_time" => nil, "reset_time_zone" => nil},
        else: %{
          "reset_weekday" => day,
          "reset_time" => time,
          "reset_time_zone" => field(params, "reset_zone")
        }

    {pause_seconds, pause_errors} =
      case pause(field(params, "pause_number"), field(params, "pause_unit")) do
        {:ok, seconds} -> {seconds, %{}}
        :error -> {nil, %{pause: [pause_error()]}}
      end

    {percent, use_up_to_errors} =
      case use_up_to(field(params, "use_up_to")) do
        {:ok, percent} -> {percent, %{}}
        :error -> {nil, %{use_up_to: [use_up_to_error()]}}
      end

    {reset |> Map.put("pause_seconds", pause_seconds) |> Map.put("use_up_to_percent", percent),
     Map.merge(pause_errors, use_up_to_errors)}
  end

  defp use_up_to(""), do: {:ok, nil}

  defp use_up_to(number) do
    if number =~ ~r/\A\d{1,7}\z/, do: {:ok, String.to_integer(number)}, else: :error
  end

  defp field(params, name) do
    case params[name] do
      value when is_binary(value) -> String.trim(value)
      _other -> ""
    end
  end

  defp pause("", _unit), do: {:ok, nil}

  defp pause(number, unit) do
    with true <- number =~ ~r/\A\d{1,7}\z/,
         {:ok, seconds} <- Map.fetch(@units, unit),
         do: {:ok, String.to_integer(number) * seconds},
         else: (_ -> :error)
  end

  @doc """
  The errors of a settings changeset by field group, each group's one message: `:resets`
  for an error of the day, the time or the time zone, `:pause` for one of Pause for, and
  `:use_up_to` for one of Use up to.
  """
  @spec errors(Ecto.Changeset.t()) :: map
  def errors(%Ecto.Changeset{errors: errors}) do
    fields = Keyword.keys(errors)

    %{}
    |> put_if(Enum.any?(fields, &(&1 in @reset_fields)), :resets, resets_error())
    |> put_if(:pause_seconds in fields, :pause, pause_error())
    |> put_if(:use_up_to_percent in fields, :use_up_to, use_up_to_error())
  end

  @doc """
  The settings that the fields `params` stand for, checked as they are saved
  (`attrs/1`, `Apiary.ModelKeys.Setting.changeset/3`) for a key of a provider with
  `limit_windows` (`Apiary.ModelKeys.limit_windows/1`): `{:ok, attrs}`, or
  `{:error, errors}` by field group, as `errors/1` has them. For a provider without
  limit windows, whose form has no Use up to, `attrs` have no `use_up_to_percent`, so a
  save keeps a percentage the key has stored.
  """
  @spec read_settings(map, [String.t()]) :: {:ok, map} | {:error, map}
  def read_settings(%{} = params, limit_windows \\ []) do
    {attrs, read_errors} = params |> attrs() |> with_use_up_to(limit_windows)
    changeset = Setting.changeset(%Setting{}, attrs, limit_windows)

    errors =
      Map.merge(read_errors, errors(changeset), fn _group, a, b -> Enum.uniq(a ++ b) end)

    if errors == %{}, do: {:ok, attrs}, else: {:error, errors}
  end

  defp with_use_up_to({attrs, errors}, []),
    do: {Map.delete(attrs, "use_up_to_percent"), Map.delete(errors, :use_up_to)}

  defp with_use_up_to(read, _limit_windows), do: read

  defp put_if(errors, true, group, message), do: Map.put(errors, group, [message])
  defp put_if(errors, false, _group, _message), do: errors

  defp resets_error,
    do: gettext("Set the day, the time and the time zone, or leave all three empty.")

  defp pause_error, do: gettext("Enter a time from 1 minute to 7 days.")

  defp use_up_to_error, do: gettext("Enter a percentage from 1 to 99.")

  @doc """
  Resets, Pause for and, for a provider with limit windows, Use up to, each a group of
  its fields with its hint under it, or its error in the hint's place. The fields are the
  form's (`fields/0`), named as its other fields.
  """
  attr :form, Phoenix.HTML.Form, required: true
  attr :errors, :map, default: %{}, doc: "the groups' errors, as `errors/1` has them"
  attr :subscription, :boolean, required: true, doc: "whether the key is a subscription's"

  attr :limit_windows, :list,
    default: [],
    doc: "the provider's limit windows (`ModelKeys.limit_windows/1`); none: no Use up to"

  def settings_fields(assigns) do
    assigns =
      assign(assigns,
        resets_errors: Map.get(assigns.errors, :resets, []),
        pause_errors: Map.get(assigns.errors, :pause, []),
        use_up_to_errors: Map.get(assigns.errors, :use_up_to, []),
        zone: assigns.form[:reset_zone].value
      )

    ~H"""
    <fieldset
      id={"#{@form[:reset_day].id}-resets"}
      class="grid gap-1.5"
      aria-describedby={group_note(@form[:reset_day].id, "resets", @resets_errors)}
    >
      <legend class="mb-1 text-[13px]/[18px] font-medium">
        {gettext("Resets")}
        <span class="font-normal text-faint">{gettext("(optional)")}</span>
      </legend>
      <div class="grid gap-3 sm:grid-cols-[minmax(0,10rem)_minmax(0,8rem)_minmax(0,1fr)]">
        <.input
          type="select"
          id={@form[:reset_day].id}
          name={@form[:reset_day].name}
          value={@form[:reset_day].value}
          label={gettext("Day")}
          prompt=""
          options={Format.weekdays()}
          class={@resets_errors != [] && "select-error"}
        />
        <.input
          type="time"
          id={@form[:reset_time].id}
          name={@form[:reset_time].name}
          value={@form[:reset_time].value}
          label={gettext("Time")}
          class={@resets_errors != [] && "input-error"}
        />
        <.input
          type="select"
          id={@form[:reset_zone].id}
          name={@form[:reset_zone].name}
          value={@zone}
          label={gettext("Time zone")}
          options={UserSettings.time_zone_options(@zone)}
          class={@resets_errors != [] && "select-error"}
        />
      </div>
      <.group_note
        id={@form[:reset_day].id}
        group="resets"
        errors={@resets_errors}
        hint={
          gettext(
            "The weekly time when this key's allowance resets. Set it if the provider sends no reset time."
          )
        }
      />
    </fieldset>

    <fieldset
      id={"#{@form[:pause_number].id}-pause"}
      class="grid gap-1.5"
      aria-describedby={group_note(@form[:pause_number].id, "pause", @pause_errors)}
    >
      <legend id={"#{@form[:pause_number].id}-legend"} class="mb-1 text-[13px]/[18px] font-medium">
        {gettext("Pause for")}
        <span class="font-normal text-faint">{gettext("(optional)")}</span>
      </legend>
      <div class="grid grid-cols-[minmax(0,7rem)_minmax(0,9rem)] gap-3">
        <.input
          type="number"
          id={@form[:pause_number].id}
          name={@form[:pause_number].name}
          value={@form[:pause_number].value}
          min="1"
          step="1"
          inputmode="numeric"
          aria-labelledby={"#{@form[:pause_number].id}-legend"}
          class={@pause_errors != [] && "input-error"}
        />
        <.input
          type="select"
          id={@form[:pause_unit].id}
          name={@form[:pause_unit].name}
          value={@form[:pause_unit].value}
          options={unit_options()}
          aria-labelledby={"#{@form[:pause_number].id}-legend"}
          class={@pause_errors != [] && "select-error"}
        />
      </div>
      <.group_note
        id={@form[:pause_number].id}
        group="pause"
        errors={@pause_errors}
        hint={pause_hint(@subscription)}
      />
    </fieldset>

    <fieldset
      :if={@limit_windows != []}
      id={"#{@form[:use_up_to].id}-use-up-to"}
      class="grid gap-1.5"
      aria-describedby={group_note(@form[:use_up_to].id, "use-up-to", @use_up_to_errors)}
    >
      <legend id={"#{@form[:use_up_to].id}-legend"} class="mb-1 text-[13px]/[18px] font-medium">
        {gettext("Use up to")}
        <span class="font-normal text-faint">{gettext("(optional)")}</span>
      </legend>
      <div class="grid grid-cols-[minmax(0,7rem)_auto] items-center gap-2">
        <.input
          type="number"
          id={@form[:use_up_to].id}
          name={@form[:use_up_to].name}
          value={@form[:use_up_to].value}
          min="1"
          max="99"
          step="1"
          inputmode="numeric"
          aria-labelledby={"#{@form[:use_up_to].id}-legend"}
          class={@use_up_to_errors != [] && "input-error"}
        />
        <span class="text-[13px]/5">%</span>
      </div>
      <.group_note
        id={@form[:use_up_to].id}
        group="use-up-to"
        errors={@use_up_to_errors}
        hint={use_up_to_hint(@limit_windows)}
      />
    </fieldset>
    """
  end

  defp use_up_to_hint(limit_windows),
    do:
      gettext(
        "Runs skip this key once its %{windows} use reaches this percentage of the allowance, until that window resets, so the rest stays for your sessions outside Qory Apiary. Empty: runs use the key up to its limit.",
        windows: windows_words(limit_windows)
      )

  # The windows in words, the last after "or": "5-hour or 7-day".
  defp windows_words(windows) do
    case Enum.map(windows, &window/1) do
      [one] ->
        one

      words ->
        {first, [last]} = Enum.split(words, -1)
        gettext("%{windows} or %{last}", windows: Enum.join(first, ", "), last: last)
    end
  end

  defp unit_options,
    do: [
      {gettext("minutes"), "minutes"},
      {gettext("hours"), "hours"},
      {gettext("days"), "days"}
    ]

  defp pause_hint(true),
    do:
      gettext(
        "How long runs skip this key after the provider returns a limit error, when no reset time is known. Empty: 1 hour."
      )

  defp pause_hint(false),
    do:
      gettext(
        "How long runs skip this key after the provider returns a limit error, when no reset time is known. Empty: 1 minute."
      )

  defp group_note(id, group, []), do: "#{id}-#{group}-hint"
  defp group_note(id, group, _errors), do: "#{id}-#{group}-error"

  attr :id, :string, required: true
  attr :group, :string, required: true
  attr :errors, :list, required: true
  attr :hint, :string, required: true

  # A group's hint, or its error in the hint's place, as a field shows a field's error.
  defp group_note(assigns) do
    ~H"""
    <p
      :if={@errors == []}
      id={"#{@id}-#{@group}-hint"}
      class="text-[12.5px]/[18px] text-muted"
    >
      {@hint}
    </p>
    <p
      :for={message <- Enum.take(@errors, 1)}
      id={"#{@id}-#{@group}-error"}
      class="flex items-center gap-1.5 text-[12.5px]/[18px] text-error"
    >
      <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
      {message}
    </p>
    """
  end

  ## A key's state

  @doc """
  The state of a key at `now`, from `states`, its states by window
  (`Apiary.ModelKeys.provider_states/2`), its Use up to percentage `percent` (nil for
  none) and its provider's `limit_windows` (`Apiary.ModelKeys.limit_windows/1`), in the
  reader's time zone:

    * `{:cooldown, until, source}` while the key is in cooldown
      (`Apiary.ModelKeys.cooldown/4`): "In cooldown until Fri 14:00", and where that time
      comes from; for a Pause for, the cooldown that applied, from the response that
      started it to its end (`cooldown_until` less `observed_at`), whatever the key's
      Pause for is now; for a window at the key's Use up to percentage, the window and
      the percentage the key has now, which the window's use may be past;
    * `{:available, segments}` otherwise, one segment per window with a utilization or a
      reset still to come: "5-hour 89%, resets 14:00".
  """
  @spec state([State.t()], DateTime.t(), pos_integer | nil, [String.t()]) ::
          {:cooldown, String.t(), String.t()} | {:available, [String.t()]}
  def state(states, %DateTime{} = now, percent \\ nil, limit_windows \\ []) do
    case ModelKeys.cooldown(states, percent, limit_windows, now) do
      {until, source} ->
        {:cooldown, gettext("In cooldown until %{time}", time: Format.week_time(until, now)),
         source(source, percent)}

      nil ->
        {:available, segments(states, now)}
    end
  end

  defp source({:use_up_to, %State{window: window}}, percent),
    do:
      gettext("%{window} at %{percent}%, this key's Use up to",
        window: window(window),
        percent: Format.number(percent)
      )

  defp source({:stored, state}, _percent), do: source(state)

  defp source(%State{source: "provider"}), do: gettext("from the provider's response")
  defp source(%State{source: "schedule"}), do: gettext("from this key's schedule")

  defp source(%State{cooldown_until: until, observed_at: observed_at}),
    do:
      gettext("no reset time given; paused for %{duration}",
        duration: pause_words(max(DateTime.diff(until, observed_at, :second), 1))
      )

  @doc """
  A Pause for in words, in its largest whole unit: "1 hour", "30 minutes", "2 days".
  """
  @spec pause_words(pos_integer) :: String.t()
  def pause_words(seconds) when is_integer(seconds) do
    cond do
      rem(seconds, 86_400) == 0 ->
        n = div(seconds, 86_400)
        ngettext("%{number} day", "%{number} days", n, number: Format.number(n))

      rem(seconds, 3600) == 0 ->
        n = div(seconds, 3600)
        ngettext("%{number} hour", "%{number} hours", n, number: Format.number(n))

      true ->
        n = max(div(seconds, 60), 1)
        ngettext("%{number} minute", "%{number} minutes", n, number: Format.number(n))
    end
  end

  defp segments(states, now) do
    Enum.flat_map(states, fn state ->
      reset = future(state.resets_at, now)
      if state.utilization || reset, do: [segment(state, reset, now)], else: []
    end)
  end

  defp future(%DateTime{} = at, now), do: if(DateTime.compare(at, now) == :gt, do: at)
  defp future(nil, _now), do: nil

  defp segment(%State{window: window, utilization: utilization}, reset, now) do
    used =
      if utilization,
        do: "#{window(window)} #{gettext("%{percent}%", percent: Format.number(utilization))}",
        else: window(window)

    if reset,
      do: gettext("%{use}, resets %{time}", use: used, time: Format.week_time(reset, now)),
      else: used
  end

  # The windows of the contract (`Apiary.ModelKeys.State`) in words; another code shows
  # as it is.
  defp window("five_hour"), do: gettext("5-hour")
  defp window("seven_day"), do: gettext("7-day")
  defp window("seven_day_opus"), do: gettext("7-day Opus")
  defp window("seven_day_sonnet"), do: gettext("7-day Sonnet")
  defp window("overage"), do: gettext("Extra usage")
  defp window("requests"), do: gettext("Requests per minute")
  defp window("tokens"), do: gettext("Tokens per minute")
  defp window("input_tokens"), do: gettext("Input tokens per minute")
  defp window("output_tokens"), do: gettext("Output tokens per minute")
  defp window("spend_limit"), do: gettext("Spend limit")
  defp window("key"), do: gettext("Limit")
  defp window(code), do: code

  @doc """
  A key's state as `state/4` has it, on one line: the state, then its source or its
  segments, each after a middle dot.
  """
  attr :id, :string, required: true
  attr :state, :any, required: true

  def state_line(%{state: {:cooldown, until, source}} = assigns) do
    assigns = assign(assigns, until: until, source: source)

    ~H"""
    <span id={@id} class="text-[13px]/5">
      <span class="font-medium">{@until}</span>
      <span class="text-muted"> · {@source}</span>
    </span>
    """
  end

  def state_line(%{state: {:available, segments}} = assigns) do
    assigns = assign(assigns, :segments, segments)

    ~H"""
    <span id={@id} class="text-[13px]/5">
      <span class="font-medium">{gettext("Available")}</span>
      <span :for={segment <- @segments} class="text-muted"> · {segment}</span>
    </span>
    """
  end

  ## A key's sign-in

  @typedoc "The sign-in of a key, as `login/2` has it."
  @type login ::
          {:signed_in, String.t() | nil}
          | {:sign_in_needed, String.t()}

  @doc """
  The sign-in of a key from its row `login` (`Apiary.ModelKeys.Login.by_key/1`), nil for a
  key that has none, in the reader's time zone:

    * `{:signed_in, refreshed}`: "Signed in. Last refresh 2026-11-12 10:04.", `refreshed`
      nil until the first refresh;
    * `{:sign_in_needed, rejected}`: the heading "Needs a new sign-in" and "OpenAI
      rejected it on 2026-11-12 10:04." ("Qory Apiary could not save the new sign-in on
      2026-11-12 10:04." for a rotated sign-in that Qory Apiary could not store, "OpenAI
      returned no account id on 2026-11-12 10:04." for an answer whose token has none).
  """
  @spec login(Login.t() | nil, Connection.t()) :: login | nil
  def login(nil, _provider), do: nil

  def login(%Login{state: "signed_in", refreshed_at: refreshed_at}, _provider),
    do: {:signed_in, refreshed_at && Format.datetime(refreshed_at)}

  def login(%Login{state: "sign_in_needed"} = login, %Connection{} = provider) do
    time = Format.datetime(login.last_failure || login.updated_at)
    {:sign_in_needed, cause_line(login.sign_in_cause, provider, time)}
  end

  # A sign-in that the provider rejected says so. For a rotated sign-in that Qory Apiary
  # could not store, Qory Apiary failed, and the line says that. An answer with no account
  # id says that.
  defp cause_line("token_not_stored", _provider, time),
    do: gettext("Qory Apiary could not save the new sign-in on %{time}.", time: time)

  defp cause_line("no_account", provider, time),
    do:
      gettext("%{vendor} returned no account id on %{time}.",
        vendor: capitalise(vendor(provider)),
        time: time
      )

  defp cause_line(_cause, provider, time),
    do:
      gettext("%{vendor} rejected it on %{time}.",
        vendor: capitalise(vendor(provider)),
        time: time
      )

  @doc "Whether `login`, a key's sign-in as `login/2` has it, is one that needs a new sign-in."
  @spec sign_in_needed?(login | nil) :: boolean
  def sign_in_needed?({:sign_in_needed, _rejected}), do: true
  def sign_in_needed?(_login), do: false

  # The company that runs the provider's API (`Apiary.Kinds.Providers.vendor/1`).
  defp vendor(%Connection{provider_kind: kind}), do: Providers.vendor(kind)

  defp capitalise(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp capitalise(text), do: text

  @doc """
  A key's sign-in as `login/2` has it: the state, or, for a sign-in that the provider
  rejected, what it needs and why, on separate lines.
  """
  attr :id, :string, required: true
  attr :login, :any, required: true

  def login_line(%{login: {:signed_in, refreshed}} = assigns) do
    assigns = assign(assigns, :refreshed, refreshed)

    ~H"""
    <span id={@id} class="grid text-[13px]/5">
      <span :if={@refreshed} class="font-medium">
        {gettext("Signed in. Last refresh %{time}.", time: @refreshed)}
      </span>
      <span :if={!@refreshed} class="font-medium">{gettext("Signed in.")}</span>
      <span class="text-muted">{stored_line()}</span>
    </span>
    """
  end

  def login_line(%{login: {:sign_in_needed, rejected}} = assigns) do
    assigns = assign(assigns, :rejected, rejected)

    ~H"""
    <span id={@id} class="grid text-[13px]/5">
      <span class="font-medium text-error">{gettext("Needs a new sign-in")}</span>
      <span class="text-muted">{@rejected}</span>
    </span>
    """
  end

  ## Sign in with ChatGPT

  # The line under a signed-in key's state.
  defp stored_line, do: gettext("Qory Apiary stores the sign-in encrypted, and no page shows it.")

  @doc """
  The device sign-in of a key's form (`ApiaryWeb.ModelKeyDevice`), in the place of the
  key field: by the state of `device`,

    * `:idle`: the button Sign in with the provider's product, such as Sign in with
      ChatGPT, with its hint; for a key that needs a new
      sign-in (`login`, as `login/2` has it), the heading and the reason above it;
    * `:starting`: the button, off, until the provider sends a code;
    * `:code`: the page to open, the code with Copy, until when it works, a spinner with
      what Qory Apiary waits for, and Cancel, which stops the sign-in;
    * `:signed_in`: the state of a new sign-in;
    * `:expired`, `:off`, `:failed`: the fix, the cause and the button.

  `errors` are the form's errors on the sign-in, as sentences or `:sign_in_missing`. `key`
  is the value id of the key a button in a list row starts the sign-in for, nil on a form.
  """
  attr :id, :string, required: true

  attr :device, :any,
    required: true,
    doc: "the sign-in as `ApiaryWeb.ModelKeyDevice` has it, or nil"

  attr :login, :any, default: nil
  attr :errors, :list, default: []
  attr :key, :string, default: nil
  attr :hint, :boolean, default: true, doc: "whether the button has its hint"

  attr :disabled, :boolean,
    default: false,
    doc: "whether the button is off, as another row's sign-in is going on"

  # A provider with no device sign-in has no button: its errors alone show.
  def sign_in_with_chatgpt(%{device: nil} = assigns) do
    assigns = assign(assigns, :words, device_words(nil))

    ~H"""
    <div :if={@errors != []} id={@id} class="grid gap-1">
      <.sign_in_error
        :for={{message, index} <- Enum.with_index(@errors)}
        id={"#{@id}-error-#{index + 1}"}
        message={message}
        product={@words.product}
      />
    </div>
    """
  end

  def sign_in_with_chatgpt(%{device: %{state: :code}} = assigns) do
    assigns = assign(assigns, :words, device_words(assigns.device))

    ~H"""
    <div id={@id} class="grid gap-2 text-[13.5px]/5">
      <p id={"#{@id}-open"}>
        <.rich text={
          rich_gettext("Open %{address} and enter this code.",
            address: {:part, :address}
          )
        }>
          <:part name={:address}>
            <a
              href={@device.verification_url}
              target="_blank"
              rel="noopener noreferrer"
              class="q-link"
            >
              {address(@device.verification_url)}
            </a>
          </:part>
        </.rich>
      </p>
      <div class="flex items-center gap-3">
        <code
          id={"#{@id}-code"}
          class="rounded-selector border border-line bg-surface px-3 py-2 font-mono text-xl tracking-wider"
        >{@device.user_code}</code>
        <.copy_button id={"#{@id}-copy"} text={@device.user_code} />
      </div>
      <p id={"#{@id}-until"} class="text-muted">
        {gettext("Approve the sign-in at %{vendor} before %{time}.",
          vendor: @words.vendor,
          time: Format.time(@device.expires_at)
        )}
      </p>
      <p id={"#{@id}-only-yours"} class="text-muted">
        {gettext("Approve only a code you started yourself.")}
      </p>
      <div class="flex items-center gap-3">
        <span class="loading loading-spinner loading-xs text-faint" aria-hidden="true" />
        <span id={"#{@id}-waiting"}>
          {gettext("Waiting for you to approve the sign-in on %{vendor}'s page.",
            vendor: @words.vendor
          )}
        </span>
        <.button id={"#{@id}-cancel"} type="button" size="xs" phx-click="device_cancel">
          {gettext("Cancel")}
        </.button>
      </div>
    </div>
    """
  end

  def sign_in_with_chatgpt(%{device: %{state: :signed_in}} = assigns) do
    ~H"""
    <div id={@id} class="grid text-[13px]/5">
      <span id={"#{@id}-state"} class="font-medium">{gettext("Signed in.")}</span>
      <span class="text-muted">{stored_line()}</span>
    </div>
    """
  end

  def sign_in_with_chatgpt(%{device: %{state: state}} = assigns)
      when state in [:expired, :off, :failed] do
    assigns = assign(assigns, :words, device_words(assigns.device))

    ~H"""
    <div id={@id} class="grid justify-items-start gap-1.5 text-[13px]/5">
      <.sign_in_needed id={@id} login={@login} />
      <span id={"#{@id}-fix"} class="text-error">
        <%= if @device.state == :off do %>
          <.rich
            :if={@words.setting}
            text={
              rich_gettext(
                "Turn on %{label} in %{product}'s security settings, or ask your %{product} workspace admin to turn it on.",
                label: {:b, @words.setting},
                product: @words.product
              )
            }
          />
        <% else %>
          {gettext("Click Sign in with %{product} for a new code.", product: @words.product)}
        <% end %>
      </span>
      <span :if={@device.state == :expired} id={"#{@id}-cause"} class="text-muted">
        {gettext("The sign-in expired before it was approved.")}
      </span>
      <span :if={@device.state == :off} id={"#{@id}-cause"} class="text-muted">
        {gettext(
          "%{vendor} returned no code, because device code sign-in for Codex is off for this %{product} account.",
          vendor: capitalise(@words.vendor),
          product: @words.product
        )}
      </span>
      <span
        :if={@device.state == :failed}
        id={"#{@id}-cause"}
        class="text-muted"
      >
        {failed_cause(@device.cause, @words.vendor)}
      </span>
      <.sign_in_button id={@id} key={@key} product={@words.product} />
    </div>
    """
  end

  def sign_in_with_chatgpt(assigns) do
    assigns = assign(assigns, :words, device_words(assigns.device))

    ~H"""
    <div id={@id} class="grid justify-items-start gap-1.5">
      <.sign_in_needed id={@id} login={@login} />
      <.sign_in_button
        id={@id}
        key={@key}
        product={@words.product}
        disabled={@disabled or @device.state == :starting}
      />
      <p :if={@hint} id={"#{@id}-hint"} class="text-[12.5px]/[18px] text-muted">
        {gettext(
          "Qory Apiary signs in to %{product} for this key. You enter a code on %{vendor}'s page, and you paste nothing.",
          product: @words.product,
          vendor: @words.vendor
        )}
      </p>
      <.sign_in_error
        :for={{message, index} <- Enum.with_index(@errors)}
        id={"#{@id}-error-#{index + 1}"}
        message={message}
        product={@words.product}
      />
    </div>
    """
  end

  # The heading and the reason of a key that needs a new sign-in, above the button, in
  # every state of the sign-in that makes a new one.
  attr :id, :string, required: true
  attr :login, :any, default: nil

  defp sign_in_needed(assigns) do
    ~H"""
    <span :if={sign_in_needed?(@login)} id={"#{@id}-needed"} class="grid text-[13px]/5">
      <span class="font-medium text-error">{gettext("Needs a new sign-in")}</span>
      <span class="text-muted">{elem(@login, 1)}</span>
    </span>
    """
  end

  # An error of the sign-in under the button: `:sign_in_missing` for a save before the
  # sign-in (`ApiaryWeb.ModelKeyDevice.errors/1`), else the sentence of the error.
  attr :id, :string, required: true
  attr :message, :any, required: true
  attr :product, :string, required: true

  defp sign_in_error(assigns) do
    ~H"""
    <p id={@id} class="flex items-center gap-1.5 text-[12.5px]/[18px] text-error">
      <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
      <%= if @message == :sign_in_missing do %>
        <span>
          <.rich text={
            rich_gettext("Click %{label}, then save. This key has no sign-in yet.",
              label: {:b, sign_in_label(@product)}
            )
          } />
        </span>
      <% else %>
        {@message}
      <% end %>
    </p>
    """
  end

  # The cause line of a failed sign-in: the status of the response that failed it, when
  # there is one; a response with no account id.
  defp failed_cause(:no_account, vendor),
    do: gettext("%{vendor} returned no account id for this sign-in.", vendor: capitalise(vendor))

  defp failed_cause(status, vendor) when is_integer(status),
    do:
      gettext("Qory Apiary could not complete the sign-in with %{vendor} (HTTP %{status}).",
        vendor: vendor,
        status: status
      )

  defp failed_cause(_unknown, vendor),
    do: gettext("Qory Apiary could not complete the sign-in with %{vendor}.", vendor: vendor)

  # The words of the device sign-in of the provider `device` is for, from its description:
  # `vendor` (`Apiary.Kinds.Providers.vendor/1`), `product`, the product the person signs in
  # with, else the vendor, and `setting`, the provider's setting that allows the sign-in,
  # nil when the description has none. A provider with no device sign-in has only its
  # errors, and no words.
  defp device_words(%{kind: kind}) do
    vendor = Providers.vendor(kind)

    case Providers.fetch(kind) do
      {:ok, %Provider{product: product, apis: apis}} ->
        %{
          vendor: vendor,
          product: product || vendor,
          setting: Enum.find_value(apis, &get_in(&1, ["oauth_device", "setting"]))
        }

      :error ->
        %{vendor: vendor, product: vendor, setting: nil}
    end
  end

  defp device_words(nil), do: %{vendor: nil, product: nil, setting: nil}

  defp sign_in_label(product), do: gettext("Sign in with %{product}", product: product)

  attr :id, :string, required: true
  attr :key, :string, default: nil
  attr :product, :string, required: true
  attr :disabled, :boolean, default: false

  defp sign_in_button(assigns) do
    ~H"""
    <.button
      id={"#{@id}-start"}
      type="button"
      phx-click="device_sign_in"
      phx-value-key={@key}
      disabled={@disabled}
    >
      {sign_in_label(@product)}
    </.button>
    """
  end

  # A page's address without its scheme, as the person reads it.
  defp address("https://" <> address), do: address
  defp address(address), do: address

  ## A key whose provider rejected its value

  @typedoc """
  The state of a key that needs a new value, as `new_key/2` has it: `{:new_key, line}`, or,
  for a key of a provider whose keys are sign-ins, the sign-in state `login/2` has.
  """
  @type new_key :: {:new_key, String.t()} | {:sign_in_needed, String.t()}

  @doc """
  The state of a key whose provider rejected its value with a 401 that a run's gateway
  reported (`Apiary.ModelKeys.Rejection`), in the reader's time zone: nil for a key with no
  rejection that counts (`Apiary.ModelKeys.rejections/1`). The line is "Anthropic rejected
  it on 2026-11-18 09:12.", under the heading "Needs a new key" (`new_key_state/1`). For a
  provider whose keys are sign-ins it is the state of a sign-in that needs a new one, with
  the heading "Needs a new sign-in" (`login_line/1`). The state has no name that a page
  shows.
  """
  @spec new_key(Rejection.t() | nil, Connection.t()) :: new_key | nil
  def new_key(nil, _provider), do: nil

  def new_key(%Rejection{rejected_at: rejected_at}, %Connection{} = provider) do
    line =
      gettext("%{vendor} rejected it on %{time}.",
        vendor: capitalise(vendor(provider)),
        time: Format.datetime(rejected_at)
      )

    if Login.provider?(provider),
      do: {:sign_in_needed, line},
      else: {:new_key, line}
  end

  @doc """
  The hint under the New value of a key that needs a new value: the stored value no longer
  works, so an empty field would keep nothing that works.
  """
  @spec new_key_hint() :: String.t()
  def new_key_hint, do: gettext("Enter a new value: the stored one no longer works.")

  @doc """
  A key that needs a new value (`new_key/2`, `{:new_key, line}`): the heading, the line, and
  the provider's key help (`ApiaryWeb.ProviderLive.Index.get_key/1`).
  """
  attr :id, :string, required: true
  attr :state, :any, required: true
  attr :provider, :any, required: true

  def new_key_state(%{state: {:new_key, line}} = assigns) do
    assigns = assign(assigns, line: line, chosen: chosen(assigns.provider))

    ~H"""
    <span id={@id} class="grid gap-1 text-[13px]/5">
      <span class="grid">
        <span class="font-medium text-error">{gettext("Needs a new key")}</span>
        <span class="text-muted">{@line}</span>
      </span>
      <ApiaryWeb.ProviderLive.Index.get_key id={"#{@id}-get-key"} chosen={@chosen} />
    </span>
    """
  end

  defp chosen(%Connection{provider_kind: kind}) do
    case Providers.fetch(kind) do
      {:ok, chosen} -> chosen
      :error -> nil
    end
  end
end

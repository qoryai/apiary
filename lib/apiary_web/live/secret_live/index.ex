defmodule ApiaryWeb.SecretLive.Index do
  @moduledoc """
  The workspace's Secrets and variables, a section of its settings
  (`ApiaryWeb.SettingsComponents`, the frame's second column) with the `secrets` feature:
  two tabs under the section's title (`ApiaryWeb.PageComponents.page_tabs/1`, links, each
  with its count), Secrets (`/:org/:workspace/settings/secrets`) and Variables
  (`…/settings/variables`). Each tab's panel holds its New and its list on the list pattern
  (a search, a Filter menu, Sort, the filters in force as tokens, all in the URL;
  `ApiaryWeb.SecretLive.Query`); one status line says a switch and what a search left.
  The second column marks the section as the page on Secrets, and as its parent
  (`aria-current="true"`) on Variables and on every page of a form, which shows no tabs.
  Nothing opens over the page: each act is at a separate path, a form a separate page
  (`ApiaryWeb.PageComponents.page_form/1`: its title, one sentence, the form, its button
  and Cancel back to the tab, the breadcrumb ending with the section and the page), and
  so is the list of a variable's targets; a deletion asks to confirm in place, on its row
  (`CoreComponents.inline_confirm/1`). Lock and Unlock act at once from the row's menu;
  their paths, which must not act as they open, ask on the row first. A confirmation the
  context refuses stays open and says why under its question.

  A run receives the variables it resolves to when it starts, and, with the `factory`
  feature, the secrets. Each tab, and each of its pages, says so once, near its top
  (`ApiaryWeb.PageComponents.not_on_runs/1`): the Variables tab, that a run receives its
  variables when it starts, and the Secrets tab, with `factory`, that a run receives these
  secrets when it starts; each, that a change reaches the next run. Without `factory` the
  Secrets tab has no such line.

  - **Secrets** (`Apiary.Secrets`): a secret's name and note, its value ids, its lock, who
    changed each value and when, and what uses it; never a value. Lock and Unlock act as a
    variable's do, in its words (`Apiary.Secrets.lock_secret/2`), and the Filter menu
    has Lock too. New secret, with one value or
    several, each with its value ID, saved at once (its rows added in the browser alone,
    by the `SecretValues` hook), then Edit name and note, Add value, Change value, Rename
    value and Delete value, and Delete secret. A value is written into a field and sent
    once: the page never renders it, nor keeps it in an assign, so the field is empty
    after a save and after a refused one, and the form the context hands back holds none
    (`Apiary.Secrets.change_secret/2`).
  - **Hosts** (`Apiary.Secrets.PackageSource`, with the features `factory` and
    `secrets`): New secret and Edit name and note have the hosts part
    (`ApiaryWeb.SecretHosts.hosts_part/1`), at the workspace's level and a target's. The
    page reads it only when Hosts has a line, and saves it with the secret
    (`Apiary.Secrets.create_secret/3`, `Apiary.Secrets.update_secret/3`); an edit whose
    Hosts is empty removes the secret's hosts. The list marks such a secret "Hosts", and
    its menu has no Add value, as it takes one value.
  - **Model provider keys** (`Apiary.Secrets.list_provider_keys/2`, with the features
    `factory` and `secrets`): the secrets whose values are the keys of a model provider
    added for this workspace alone, in the Secrets tab among the others, each with its
    provider's name, "Model provider key", and a mask on each value's line, never the key.
    Change value and Delete value write them as the provider's keys
    (`Apiary.Connections.set_provider_key/5`, `Apiary.Connections.update_provider_key/4`
    and `Apiary.Connections.delete_provider_key/3`), under `provider.write`; Change value
    also takes the key's settings, Resets and Pause for (`Apiary.ModelKeys.Setting`),
    written with it. A key is added in Organisation settings › Model provider keys, and its
    name is set there, on New model provider key and Edit key: such a secret has no Add
    value and no Rename value. A key's line shows its name, with the identity line under a
    key that has a label (`Apiary.ModelKeys.Identity`), never its value id. For
    a provider whose keys are logins (`Apiary.ModelKeys.Login`), Change value has the
    button Sign in with ChatGPT in place of the Value field (a device sign-in,
    `Apiary.ModelKeys.DeviceSignIn`), and a save before the person has signed in writes
    nothing.
    Delete secret is refused while the provider links the secret, and Edit name and note is
    not offered.
  - **Variables** (`Apiary.Variables`): the workspace's variables, each with its value, which
    is plain configuration, its lock, and the targets that override the value or whose
    value a lock sets aside, from their resolution
    (`Apiary.Variables.repository_overrides/1`). New variable, Change value, Lock and
    Unlock, Delete variable, and the targets of a variable. A name beginning
    `QORY_` is refused by the context; any other name on Forager's deny list is
    saved, and the page warns (`Apiary.Variables.Denied`), as it does for an `AGENT_`
    name whose name without the prefix is on the list (`Apiary.Variables.Agent`). On every
    view of the tab, a line under the line of what a run receives says that the agent reads
    every variable.

  - **A target's Secrets and variables tab** (`/:org/:workspace/targets/tg_…/secrets` and
    `…/variables`): the two views at the target's level, under the target's header and
    tabs (`ApiaryWeb.TargetLive.Show.frame/3`), with each form and confirmation at a path
    under its view's. It lists the target's secrets and variables alone
    (`Apiary.Secrets.list_secrets/2`, `Apiary.Variables.list_variables/2`), and has no
    lock, no Targets column, no model provider keys and no line
    on `AGENT_`, and its Variables view no Filter menu. An id of no target of the
    workspace is not found, and a secret or a variable of another level is answered as
    one that is gone.

  Every member reads both views; owners and admins change them (`secret.write`,
  `variable.edit`), and a reader who may not sees the page without its controls, and
  one line that says who changes it. What each may is asked of `Apiary.Access`, and the
  context functions ask again.
  """
  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :secrets
  on_mount {ApiaryWeb.Access, :"secret.read"}

  alias Apiary.{Access, Connections, ModelKeys, Secrets, Variables}
  alias Apiary.Connections.Connection
  alias Apiary.ModelKeys.{Identity, Login, Setting}
  alias Apiary.Secrets.{PackageSource, Secret, Value}
  alias ApiaryWeb.SecretHosts
  alias Apiary.Runs.Target
  alias Apiary.Variables.{Agent, Denied, Variable}
  alias ApiaryWeb.{ModelKeyComponents, ModelKeyDevice, People, SettingsComponents, UserAuth}
  alias ApiaryWeb.TargetLive
  alias ApiaryWeb.SecretLive.Query

  import ApiaryWeb.TargetComponents,
    only: [target_label: 3, target_path: 2, target_path: 3]

  # The acts of each view, each at a path of its own.
  @secret_acts [
    :new_secret,
    :edit_secret,
    :add_value,
    :change_value,
    :rename_value,
    :delete_value,
    :lock_secret,
    :unlock_secret,
    :delete_secret
  ]

  # The acts that are a page of the section: the forms, and the targets of a variable;
  # the rest are confirmations in place, on the row they act on.
  @pages [
    :new_secret,
    :edit_secret,
    :add_value,
    :change_value,
    :rename_value,
    :new_variable,
    :change_variable,
    :variable_targets
  ]

  # Past this many repositories, a variable's list of them has a search.
  @find_from 10

  @impl true
  # A form of a target's secrets or variables: a page of the target's tab, without its
  # header and tabs, as the Policy tab's rule form; the breadcrumb ends with the tab and the
  # page.
  def render(%{target: %Target{}, act: act} = assigns) when act in @pages do
    assigns = assign(assigns, :sentence, form_sentence(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:targets}
      target={@target.id}
      width="list"
    >
      <:crumb navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/targets"}>
        {gettext("Targets")}
      </:crumb>
      <:crumb navigate={target_path(@current_scope, @target)}>
        <.target_name path={@target.path} system={@target.system} shared={@shared} />
      </:crumb>
      <:crumb patch={list_path(@current_scope, @view, @query, @target)}>
        {gettext("Secrets and variables")}
      </:crumb>
      <:crumb>{crumb_words(@act)}</:crumb>

      <.page_form
        id={if @view == :secrets, do: "secret-page", else: "variable-page"}
        title={form_title(assigns)}
        cancel={list_path(@current_scope, @view, @query, @target)}
        cancel_by="patch"
      >
        <:description :if={@sentence}>{@sentence}</:description>
        <.not_on_runs :if={@view == :variables or @package_shown}>
          {not_on_runs_words(@view)}
        </.not_on_runs>
        <.form_page {assigns} />
      </.page_form>
    </Layouts.app>
    """
  end

  # A target's Secrets and variables tab: the target's header and tabs, then the
  # section's two tabs, Secrets and Variables, and the panel of the one open, at the
  # target's level.
  def render(%{target: %Target{}} = assigns) do
    assigns = list_assigns(assigns)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:targets}
      target={@target.id}
      width="list"
    >
      <:crumb navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/targets"}>
        {gettext("Targets")}
      </:crumb>
      <:crumb navigate={target_path(@current_scope, @target)}>
        <.target_name path={@target.path} system={@target.system} shared={@shared} />
      </:crumb>

      <TargetLive.Show.target_header
        target={@target}
        shared={@shared}
        pinned={@pinned}
        facts={@facts}
        security={@security}
      />
      <TargetLive.Show.target_tabs
        scope={@current_scope}
        target={@target}
        security={@security}
        variables={@variables_tab}
        current={:variables}
      />

      <.secrets_tabs {assigns} />

      <div id="secrets-tabs-panel" class="grid gap-5">
        <.panel {assigns} />
      </div>
    </Layouts.app>
    """
  end

  # A form is a page of its own (`ApiaryWeb.PageComponents.page_form/1`): the section's
  # list beside it as the frame's second column, the breadcrumb ending with the section and
  # the page, its title, one sentence, the line of what a run receives (`not_on_runs_words/1`),
  # the form, its button and Cancel back to the tab.
  def render(%{act: act} = assigns) when act in @pages do
    assigns = assign(assigns, :sentence, form_sentence(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:settings}
      sections={@sections}
      section={:secrets}
      section_path={list_path(@current_scope, @view, @query)}
      section_current="true"
    >
      <:crumb>{crumb_words(@act)}</:crumb>

      <.page_form
        id={if @view == :secrets, do: "secret-page", else: "variable-page"}
        title={form_title(assigns)}
        cancel={list_path(@current_scope, @view, @query)}
        cancel_by="patch"
      >
        <:description :if={@sentence}>{@sentence}</:description>
        <div class="grid gap-1">
          <.not_on_runs :if={@view == :variables or @package_shown}>
            {not_on_runs_words(@view)}
          </.not_on_runs>
        </div>
        <.form_page {assigns} />
      </.page_form>
    </Layouts.app>
    """
  end

  # The section: its title and sentence, then its two tabs, Secrets and Variables, each a
  # link with an address of its own (`page_tabs/1`, not an ARIA tablist) that wraps and
  # does not stick. Under them the panel of the tab: the line of what a run receives
  # (`not_on_runs_words/1`), who changes them, its New beside its search, Filter and Sort,
  # and its list.
  # One status line, there from the start and outside both tabs' parts, says a switch
  # ("Variables, 7") and what a search left.
  def render(assigns) do
    assigns = list_assigns(assigns)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:settings}
      sections={@sections}
      section={:secrets}
    >
      <.settings_page
        section={:secrets}
        measure="list"
        title={gettext("Secrets and variables")}
      >
        <:subtitle>
          {gettext("A secret is never shown again once it is saved; a variable is plain text.")}
        </:subtitle>

        <.secrets_tabs {assigns} />

        <div id="secrets-tabs-panel" class="grid gap-5">
          <.panel {assigns} />
        </div>
      </.settings_page>
    </Layouts.app>
    """
  end

  # The section's two tabs, Secrets and Variables, the section's or a target's.
  defp secrets_tabs(assigns) do
    ~H"""
    <.page_tabs
      id="secrets-tabs"
      label={gettext("Secrets and variables")}
      current={@view}
      place="section"
    >
      <:tab
        key={:secrets}
        patch={list_path(@current_scope, :secrets, Query.for_secrets(@query), @target)}
        count={length(@secrets)}
      >
        {gettext("Secrets")}
      </:tab>
      <:tab
        key={:variables}
        patch={list_path(@current_scope, :variables, Query.for_variables(@query), @target)}
        count={length(@variables)}
      >
        {gettext("Variables")}
      </:tab>
    </.page_tabs>
    """
  end

  # What a view's list shows: the filters in force as tokens, the rows the search and the
  # filters leave, and all its rows.
  defp list_assigns(assigns),
    do:
      assign(assigns,
        tokens: Query.tokens(assigns.query),
        shown:
          if(assigns.view == :secrets,
            do: Query.secrets(assigns.secrets, assigns.query, assigns.identities),
            else: Query.variables(assigns.variables, assigns.targets, assigns.query)
          ),
        listed: if(assigns.view == :secrets, do: assigns.secrets, else: assigns.variables)
      )

  # The panel of a view, on the section and on a target's tab: the line of what a run
  # receives, which variables the agent reads (the workspace's alone), who changes them,
  # the bar, the status line and the list.
  defp panel(assigns) do
    ~H"""
    <div class="-mt-2 grid gap-1">
      <.not_on_runs :if={@view == :variables or @package_shown}>
        {not_on_runs_words(@view)}
      </.not_on_runs>
      <p
        :if={(@view == :secrets && !@may_write) || (@view == :variables && !@may_edit)}
        id="secrets-read-only"
        class="text-[13px]/5 text-muted"
      >
        {only_admins_change(@current_scope, write_action(@view))}
      </p>
    </div>

    <.secrets_bar :if={@view == :secrets} {assigns} />
    <.variables_bar :if={@view == :variables} {assigns} />

    <%!-- Always there, so a screen reader hears the tab it switched to and what the
         search left. Out of sight unless a search narrowed the list. --%>
    <div
      id="secrets-and-variables-status"
      role="status"
      class={["q-status", !(Query.narrowed?(@query) && @listed != []) && "sr-only"]}
    >
      <span :if={@switched} class="sr-only">{switch_words(@view, length(@listed))}</span>
      <p :if={Query.narrowed?(@query) && @listed != []} class="text-[13px] text-muted">
        {match_words(@view, length(@shown))}
      </p>
    </div>

    <.secrets_list :if={@view == :secrets} {assigns} />
    <.variables_list :if={@view == :variables} {assigns} />
    """
  end

  # What the status line says after a switch: the tab, and how many it holds.
  defp switch_words(:secrets, number),
    do: gettext("Secrets, %{number}", number: Format.number(number))

  defp switch_words(:variables, number),
    do: gettext("Variables, %{number}", number: Format.number(number))

  # What it says while a search or a filter narrows the list.
  defp match_words(:secrets, number),
    do:
      ngettext("%{number} secret matches", "%{number} secrets match", number,
        number: Format.number(number)
      )

  defp match_words(:variables, number),
    do:
      ngettext("%{number} variable matches", "%{number} variables match", number,
        number: Format.number(number)
      )

  # The one line each tab, and each of its pages, says of what it holds: a run receives
  # the variables it resolves to when it starts, and, with the `factory` feature, the
  # secrets; without it, the Secrets tab has no line.
  defp not_on_runs_words(:variables),
    do: gettext("A run receives these variables when it starts. A change reaches the next run.")

  defp not_on_runs_words(_view),
    do: gettext("A run receives these secrets when it starts. A change reaches the next run.")

  ## The secrets

  # The tab's New, beside its search, Filter and Sort while it holds any, and the filters
  # in force.
  defp secrets_bar(assigns) do
    ~H"""
    <div :if={@may_write || @secrets != []} class="q-bar">
      <.button
        :if={@may_write}
        id="new-secret"
        variant="primary"
        patch={secrets_path(@current_scope, @target, ["new"])}
      >
        <.icon name="hero-plus-micro" class="size-4" /> {gettext("New secret")}
      </.button>
      <.list_search
        :if={@secrets != []}
        id="secrets-search"
        value={@query.q}
        label={gettext("Find a secret")}
        placeholder={gettext("Find a secret by name or value ID")}
        change="find"
      />
      <.filter_menu :if={@secrets != []} id="secrets-filter" count={length(@tokens)}>
        <.menu_heading title={gettext("Values")} />
        <.menu_item
          :for={{values, words} <- [one: gettext("One value"), several: gettext("Several values")]}
          id={"secrets-filter-values-#{values}"}
          patch={
            list_path(@current_scope, :secrets, Query.toggle(@query, {:values, values}), @target)
          }
          checked={@query.values == values}
        >
          {words}
        </.menu_item>
        <%!-- A target's secret has no lock. --%>
        <.menu_heading :if={!@target} title={gettext("Lock")} />
        <.menu_item
          :for={{lock, words} <- [yes: gettext("Locked"), no: gettext("Not locked")]}
          :if={!@target}
          id={"secrets-filter-lock-#{lock}"}
          patch={list_path(@current_scope, :secrets, Query.toggle(@query, {:lock, lock}))}
          checked={@query.lock == lock}
        >
          {words}
        </.menu_item>
      </.filter_menu>
      <.sort_menu :if={@secrets != []} id="secrets-sort" current={sort_words(@query.sort)}>
        <.menu_item
          :for={sort <- [:name, :changed]}
          id={"secrets-sort-#{sort}"}
          patch={list_path(@current_scope, :secrets, %{@query | sort: sort}, @target)}
          checked={@query.sort == sort}
        >
          {sort_words(sort)}
        </.menu_item>
      </.sort_menu>
    </div>

    <.filter_tokens
      id="secrets-tokens"
      clear={list_path(@current_scope, :secrets, Query.clear(@query), @target)}
    >
      <:token
        :for={token <- @tokens}
        id={"secrets-token-#{elem(token, 0)}"}
        patch={list_path(@current_scope, :secrets, Query.toggle(@query, token), @target)}
        label={gettext("Remove the filter %{filter}", filter: token_words(token))}
      >
        {token_words(token)}
      </:token>
    </.filter_tokens>
    """
  end

  defp secrets_list(assigns) do
    ~H"""
    <div :if={@secrets == []} id="secrets-empty">
      <.empty_state
        icon="hero-lock-closed"
        tone="neutral"
        title={gettext("No secrets yet")}
      >
        {secret_sentence()}
        <:actions :if={@may_write}>
          <.button patch={secrets_path(@current_scope, @target, ["new"])}>
            {gettext("New secret")}
          </.button>
        </:actions>
      </.empty_state>
    </div>

    <.empty_state
      :if={@secrets != [] && @shown == []}
      icon={nil}
      tone="neutral"
      title={gettext("No secret matches")}
    >
      <:actions>
        <.button patch={list_path(@current_scope, :secrets, Query.clear(@query), @target)}>
          {gettext("Clear the search")}
        </.button>
      </:actions>
    </.empty_state>

    <.table
      :if={@shown != []}
      id="secrets"
      label={gettext("Secrets")}
      rows={secret_rows(@shown)}
      row_id={&row_id(&1, @identities)}
      confirming={secret_confirming(@act, @secret, @value, @identities)}
    >
      <:col :let={row} label={gettext("Name")} kind="title">
        <%= case row do %>
          <% {:secret, secret} -> %>
            <span class="q-nm">
              <span class="q-title font-mono" title={secret.name}>{secret.name}</span>
              <span :if={secret.note} class="q-side" title={secret.note}>{secret.note}</span>
              <span
                :if={@keys[secret.id]}
                id={"#{row_id(row, @identities)}-provider"}
                class="q-side"
                title={@keys[secret.id].name}
              >
                {@keys[secret.id].name}
              </span>
            </span>
          <% {:value, secret, value} -> %>
            <span class="flex items-center gap-1.5 pl-4 text-[12.5px] font-normal text-muted">
              <.icon name="hero-arrow-turn-down-right-micro" class="size-3.5 text-faint" />
              <span
                :if={@keys[secret.id]}
                id={"#{row_id(row, @identities)}-value-id"}
                class="grid"
              >
                <span :if={value.label} class="text-base-content">{value.label}</span>
                <span>{@identities[value.id]}</span>
              </span>
              <span
                :if={!@keys[secret.id]}
                class="font-mono"
                id={"#{row_id(row, @identities)}-value-id"}
              >
                {value.value_id}
              </span>
            </span>
        <% end %>
      </:col>
      <:col :let={row} label={gettext("Values")}>
        <%= case row do %>
          <% {:secret, secret} -> %>
            {values_words(secret, @keys, @package_shown)}
          <% {:value, _secret, _value} -> %>
        <% end %>
      </:col>
      <%!-- The lock is the workspace's secrets': none at a target's level, nor on a model
           provider's keys. --%>
      <:col :let={row} :if={!@target} label={gettext("Lock")}>
        <%= case row do %>
          <% {:secret, secret} -> %>
            <.lock_of
              :if={!@keys[secret.id]}
              id={"secret-#{secret.public_id}-lock"}
              locked={secret.locked}
              entry={Variables.Resolution.entry(@resolution, secret.name)}
            />
          <% {:value, _secret, _value} -> %>
        <% end %>
      </:col>
      <:col :let={row} label={gettext("Changed")} from="sm">
        <.changed
          changed={changed_of(row)}
          people={@people}
          reader={@current_scope.user.email}
        />
      </:col>
      <:col :let={row} label={gettext("Used by")} from="sm">
        <%= case row do %>
          <% {:secret, secret} -> %>
            <span :if={Map.get(@uses, secret.id, []) == []} class="q-faint">
              {gettext("Not used")}
            </span>
            <span
              :if={Map.get(@uses, secret.id, []) != []}
              id={"#{row_id(row, @identities)}-used-by"}
              class="q-cut"
              title={used_by(@uses, secret.id)}
            >
              {used_by(@uses, secret.id)}
            </span>
          <% {:value, _secret, _value} -> %>
        <% end %>
      </:col>
      <:action :let={row}>
        <.secret_menu
          :if={if key_row?(row, @keys), do: @may_write_keys, else: @may_write}
          row={row}
          scope={@current_scope}
          target={@target}
          key={key_row?(row, @keys)}
          identities={@identities}
        />
      </:action>
      <:confirm :let={row}>
        <.secret_confirm
          act={@act}
          row={row}
          identities={@identities}
          refusal={@refusal}
          targets={secret_targets(row, @targets)}
          cancel={list_path(@current_scope, :secrets, @query, @target)}
        />
      </:confirm>
    </.table>
    """
  end

  # How many values a secret has; for a model provider's keys, after "Model provider key",
  # and for a secret with hosts, where the part is shown, after "Hosts".
  defp values_words(%Secret{values: [%Value{value_id: nil}]} = secret, _keys, package_shown) do
    if package_shown and package_source?(secret),
      do: Enum.join([gettext("Hosts"), gettext("One value")], " · "),
      else: gettext("One value")
  end

  defp values_words(%Secret{} = secret, keys, _package_shown) do
    count =
      ngettext("%{number} value", "%{number} values", length(secret.values),
        number: Format.number(length(secret.values))
      )

    if Map.has_key?(keys, secret.id),
      do: Enum.join([gettext("Model provider key"), count], " · "),
      else: count
  end

  defp package_source?(%Secret{package_source: %PackageSource{}}), do: true
  defp package_source?(%Secret{}), do: false

  # A secret is one row; a secret with several values, or one value with a value id, has
  # a line under it for each value, with the value's own acts.
  defp secret_rows(secrets) do
    Enum.flat_map(secrets, fn
      %Secret{values: [%Value{value_id: nil}]} = secret -> [{:secret, secret}]
      %Secret{} = secret -> [{:secret, secret} | Enum.map(secret.values, &{:value, secret, &1})]
    end)
  end

  # Whether the row is of a model provider's keys, which `provider.write` changes.
  defp key_row?({:secret, secret}, keys), do: Map.has_key?(keys, secret.id)
  defp key_row?({:value, secret, _value}, keys), do: Map.has_key?(keys, secret.id)

  # The id of a row in the page's source. The page shows a model key by its name and
  # identity line, not its value id: its row has the key's row id, which is in `identities`.
  defp row_id({:secret, secret}, _identities), do: "secret-#{secret.public_id}"

  defp row_id({:value, secret, value}, identities) do
    segment = if Map.has_key?(identities, value.id), do: value.id, else: value.value_id
    "secret-#{secret.public_id}-#{segment}"
  end

  # The names of what uses a secret, as its Used by cell shows them and as its title holds
  # them whole.
  defp used_by(uses, secret_id),
    do: uses |> Map.get(secret_id, []) |> Enum.map(& &1.name) |> Enum.uniq() |> Enum.join(", ")

  # Who changed what the row shows last, and when: a value's own change, or for a secret
  # of one value that value's, else the secret's.
  defp changed_of({:value, _secret, value}), do: %{at: value.updated_at, by: value.updated_by_id}

  defp changed_of({:secret, %Secret{values: [%Value{value_id: nil} = value]}}),
    do: %{at: value.updated_at, by: value.updated_by_id}

  defp changed_of({:secret, secret}), do: %{at: secret.updated_at, by: secret.updated_by_id}

  attr :changed, :map, required: true, doc: "when, and by whose user id"
  attr :people, :map, required: true
  attr :reader, :string, required: true, doc: "the reader's address"

  defp changed(assigns) do
    assigns =
      assign(assigns,
        at: assigns.changed.at,
        by: People.account(assigns.people, assigns.changed.by)
      )

    ~H"""
    <span class="tabular-nums">
      <%= if @by do %>
        <.rich text={
          rich_gettext("%{time} by %{person}", time: {:part, :time}, person: letter(@by, @reader))
        }>
          <:part name={:time}><.time_ago at={@at} /></:part>
        </.rich>
      <% else %>
        <.time_ago at={@at} />
      <% end %>
    </span>
    """
  end

  # Who changed it, in a sentence: their first letter, with the address as its tooltip
  # (`ApiaryWeb.CoreComponents.avatar/1`).
  defp letter(email, reader) do
    assigns = %{email: email, reader: reader}
    ~H|<.avatar email={@email} reader={@reader} size="xs" />|
  end

  attr :row, :any, required: true
  attr :scope, :any, required: true
  attr :target, Target, default: nil, doc: "the target whose tab the page is, if any"
  attr :key, :boolean, default: false, doc: "a model provider's keys, whose name stays"
  attr :identities, :map, default: %{}, doc: "the identity line of each model key, by row id"

  defp secret_menu(%{row: {:secret, secret}} = assigns) do
    assigns = assign(assigns, secret: secret, one: match?([%Value{value_id: nil}], secret.values))

    ~H"""
    <.row_menu
      id={"secret-#{@secret.public_id}-menu"}
      label={gettext("Actions for %{name}", name: @secret.name)}
    >
      <.menu_item
        :if={@one}
        id={"secret-#{@secret.public_id}-change"}
        patch={secret_path(@scope, @target, @secret, :change_value)}
        aria-label={gettext("Change value of %{name}", name: @secret.name)}
      >
        {gettext("Change value…")}
      </.menu_item>
      <.menu_item
        :if={!@key and not package_source?(@secret)}
        id={"secret-#{@secret.public_id}-add"}
        patch={secret_path(@scope, @target, @secret, :add_value)}
        aria-label={gettext("Add value to %{name}", name: @secret.name)}
      >
        {gettext("Add value…")}
      </.menu_item>
      <.menu_item
        :if={!@key}
        id={"secret-#{@secret.public_id}-edit"}
        patch={secret_path(@scope, @target, @secret, :edit)}
        aria-label={gettext("Edit name and note of %{name}", name: @secret.name)}
      >
        {gettext("Edit name and note…")}
      </.menu_item>
      <%!-- A lock is undone by an unlock: each acts at once, as a variable's. A target's
           secret and a model provider's keys have none. --%>
      <.menu_item
        :if={!@key && !@target && !@secret.locked}
        id={"secret-#{@secret.public_id}-lock-item"}
        phx-click="lock_secret"
        phx-value-id={@secret.public_id}
        aria-label={gettext("Lock %{name}", name: @secret.name)}
      >
        {gettext("Lock")}
      </.menu_item>
      <.menu_item
        :if={!@key && !@target && @secret.locked}
        id={"secret-#{@secret.public_id}-unlock-item"}
        phx-click="unlock_secret"
        phx-value-id={@secret.public_id}
        aria-label={gettext("Unlock %{name}", name: @secret.name)}
      >
        {gettext("Unlock")}
      </.menu_item>
      <.menu_divider />
      <.menu_item
        id={"secret-#{@secret.public_id}-delete"}
        patch={secret_path(@scope, @target, @secret, :delete)}
        aria-label={gettext("Delete secret %{name}", name: @secret.name)}
      >
        {gettext("Delete secret…")}
      </.menu_item>
    </.row_menu>
    """
  end

  defp secret_menu(%{row: {:value, secret, value}} = assigns) do
    assigns =
      assign(assigns,
        secret: secret,
        value: value,
        id: row_id(assigns.row, assigns.identities),
        shown: value_name(assigns.identities, value)
      )

    ~H"""
    <.row_menu
      id={"#{@id}-menu"}
      label={gettext("Actions for %{value} of %{name}", value: @shown, name: @secret.name)}
    >
      <.menu_item
        id={"#{@id}-change"}
        patch={value_path(@scope, @target, @secret, @value, :change, @key)}
        aria-label={
          gettext("Change value %{value} of %{name}",
            value: @shown,
            name: @secret.name
          )
        }
      >
        {gettext("Change value…")}
      </.menu_item>
      <.menu_item
        :if={!@key}
        id={"#{@id}-rename"}
        patch={value_path(@scope, @target, @secret, @value, :rename, @key)}
        aria-label={
          gettext("Rename value %{value_id} of %{name}",
            value_id: @shown,
            name: @secret.name
          )
        }
      >
        {gettext("Rename value…")}
      </.menu_item>
      <.menu_divider :if={length(@secret.values) > 1} />
      <.menu_item
        :if={length(@secret.values) > 1}
        id={"#{@id}-delete"}
        patch={value_path(@scope, @target, @secret, @value, :delete, @key)}
        aria-label={
          gettext("Delete value %{value} of %{name}",
            value: @shown,
            name: @secret.name
          )
        }
      >
        {gettext("Delete value…")}
      </.menu_item>
    </.row_menu>
    """
  end

  ## The variables

  # The tab's New, beside its search and Sort while it holds any, its Filter on the
  # workspace's section only, and the filters in force.
  defp variables_bar(assigns) do
    ~H"""
    <div :if={@may_edit || @variables != []} class="q-bar">
      <.button
        :if={@may_edit}
        id="new-variable"
        variant="primary"
        patch={new_variable_path(@current_scope, @target)}
      >
        <.icon name="hero-plus-micro" class="size-4" /> {gettext("New variable")}
      </.button>
      <.list_search
        :if={@variables != []}
        id="variables-search"
        value={@query.q}
        label={gettext("Find a variable")}
        placeholder={gettext("Find a variable by name or value")}
        change="find"
      />
      <%!-- Lock and Targets count the workspace's variables' overrides: none at a target's
           level. --%>
      <.filter_menu
        :if={@variables != [] && !@target}
        id="variables-filter"
        count={length(@tokens)}
      >
        <.menu_heading title={gettext("Lock")} />
        <.menu_item
          :for={{lock, words} <- [yes: gettext("Locked"), no: gettext("Not locked")]}
          id={"variables-filter-lock-#{lock}"}
          patch={list_path(@current_scope, :variables, Query.toggle(@query, {:lock, lock}))}
          checked={@query.lock == lock}
        >
          {words}
        </.menu_item>
        <.menu_heading title={gettext("Targets")} />
        <.menu_item
          id="variables-filter-targets-own"
          patch={list_path(@current_scope, :variables, Query.toggle(@query, {:targets, :own}))}
          checked={@query.targets == :own}
          multiple
        >
          {gettext("Set by a target too")}
        </.menu_item>
      </.filter_menu>
      <.sort_menu :if={@variables != []} id="variables-sort" current={sort_words(@query.sort)}>
        <.menu_item
          :for={sort <- [:name, :changed]}
          id={"variables-sort-#{sort}"}
          patch={list_path(@current_scope, :variables, %{@query | sort: sort}, @target)}
          checked={@query.sort == sort}
        >
          {sort_words(sort)}
        </.menu_item>
      </.sort_menu>
    </div>

    <.filter_tokens
      id="variables-tokens"
      clear={list_path(@current_scope, :variables, Query.clear(@query), @target)}
    >
      <:token
        :for={token <- @tokens}
        id={"variables-token-#{elem(token, 0)}"}
        patch={list_path(@current_scope, :variables, Query.toggle(@query, token), @target)}
        label={gettext("Remove the filter %{filter}", filter: token_words(token))}
      >
        {token_words(token)}
      </:token>
    </.filter_tokens>
    """
  end

  defp variables_list(assigns) do
    ~H"""
    <div :if={@variables == []} id="variables-empty">
      <.empty_state
        icon="hero-variable"
        tone="neutral"
        title={gettext("No variables yet")}
      >
        {variable_sentence()}
        <:actions :if={@may_edit}>
          <.button patch={new_variable_path(@current_scope, @target)}>
            {gettext("New variable")}
          </.button>
        </:actions>
      </.empty_state>
    </div>

    <.empty_state
      :if={@variables != [] && @shown == []}
      icon={nil}
      tone="neutral"
      title={gettext("No variable matches")}
    >
      <:actions>
        <.button patch={list_path(@current_scope, :variables, Query.clear(@query), @target)}>
          {gettext("Clear the search")}
        </.button>
      </:actions>
    </.empty_state>

    <.table
      :if={@shown != []}
      id="variables"
      label={gettext("Variables")}
      rows={@shown}
      row_id={&"variable-#{&1.id}"}
      confirming={variable_confirming(@act, @variable)}
    >
      <:col :let={variable} label={gettext("Name")} kind="title">
        <span class="q-nm">
          <span class="q-title q-cut font-mono" title={variable.name}>{variable.name}</span>
          <.state_word
            :if={warned?(variable.name)}
            id={"variable-#{variable.id}-denied"}
            hot
          >
            {gettext("No run receives it")}
          </.state_word>
        </span>
      </:col>
      <:col :let={variable} label={gettext("Value")}>
        <span
          id={"variable-#{variable.id}-value"}
          class="q-cut max-w-[28ch] font-mono text-[12.5px]"
          title={variable.value}
        >
          {variable.value}
        </span>
      </:col>
      <%!-- The lock and the overrides are the workspace's variables': none at a target's
           level. --%>
      <:col :let={variable} :if={!@target} label={gettext("Lock")}>
        <.lock_of
          id={"variable-#{variable.id}-lock"}
          locked={variable.locked}
          entry={Variables.Resolution.entry(@resolution, variable.name)}
        />
      </:col>
      <:col :let={variable} :if={!@target} label={gettext("Targets")} from="sm">
        <.targets_of
          id={"variable-#{variable.id}-targets"}
          variable={variable}
          targets={Map.get(@targets, String.downcase(variable.name), [])}
          path={variable_path(@current_scope, nil, variable, :targets)}
        />
      </:col>
      <:col :let={variable} label={gettext("Changed")} from="md">
        <.changed
          changed={%{at: variable.updated_at, by: variable.updated_by_id}}
          people={@people}
          reader={@current_scope.user.email}
        />
      </:col>
      <:action :let={variable}>
        <.row_menu
          :if={@may_edit}
          id={"variable-#{variable.id}-menu"}
          label={gettext("Actions for %{name}", name: variable.name)}
        >
          <.menu_item
            id={"variable-#{variable.id}-change"}
            patch={variable_path(@current_scope, @target, variable, :change)}
            aria-label={gettext("Change value of %{name}", name: variable.name)}
          >
            {gettext("Change value…")}
          </.menu_item>
          <%!-- A lock is undone by an unlock: each acts at once, and the flash says what
               it did to the targets. --%>
          <.menu_item
            :if={!variable.locked && !@target}
            id={"variable-#{variable.id}-lock-item"}
            phx-click="lock_variable"
            phx-value-id={variable.id}
            aria-label={gettext("Lock %{name}", name: variable.name)}
          >
            {gettext("Lock")}
          </.menu_item>
          <.menu_item
            :if={variable.locked && !@target}
            id={"variable-#{variable.id}-unlock-item"}
            phx-click="unlock_variable"
            phx-value-id={variable.id}
            aria-label={gettext("Unlock %{name}", name: variable.name)}
          >
            {gettext("Unlock")}
          </.menu_item>
          <.menu_divider />
          <.menu_item
            id={"variable-#{variable.id}-delete"}
            patch={variable_path(@current_scope, @target, variable, :delete)}
            aria-label={gettext("Delete variable %{name}", name: variable.name)}
          >
            {gettext("Delete variable…")}
          </.menu_item>
        </.row_menu>
      </:action>
      <:confirm :let={variable}>
        <.variable_confirm
          act={@act}
          variable={variable}
          target={@target}
          refusal={@refusal}
          targets={Map.get(@targets, String.downcase(variable.name), [])}
          cancel={list_path(@current_scope, :variables, @query, @target)}
        />
      </:confirm>
    </.table>
    """
  end

  attr :id, :string, required: true
  attr :locked, :boolean, required: true
  attr :entry, :map, default: nil

  # Said only when it is not the usual: the workspace's lock of a variable or a secret, or
  # a lock above the workspace that sets the workspace's aside.
  defp lock_of(assigns) do
    ~H"""
    <%= cond do %>
      <% @entry && :workspace in @entry.ignored -> %>
        <.state_word id={@id} hot class="q-stw-wrap">
          {gettext("Set aside: locked above the workspace")}
        </.state_word>
      <% @locked -> %>
        <span id={@id} class="inline-flex items-center gap-1">
          <.icon name="hero-lock-closed-micro" class="size-3.5 text-faint" />{gettext("Locked")}
        </span>
      <% true -> %>
        <span id={@id} class="sr-only">{gettext("Not locked")}</span>
    <% end %>
    """
  end

  attr :id, :string, required: true
  attr :variable, Variable, required: true
  attr :targets, :list, required: true
  attr :path, :string, required: true

  defp targets_of(assigns) do
    assigns =
      assign(assigns,
        own: Enum.count(assigns.targets, &(&1.state == :own)),
        ignored: Enum.count(assigns.targets, &(&1.state == :ignored))
      )

    ~H"""
    <span :if={@targets == []} id={@id} class="q-faint">{gettext("No overrides")}</span>
    <.link :if={@targets != []} id={@id} patch={@path} class="q-parts hover:underline">
      <span :if={@own > 0}>
        {ngettext("%{number} target overrides it", "%{number} targets override it", @own,
          number: Format.number(@own)
        )}
      </span>
      <span :if={@own > 0 && @ignored > 0} aria-hidden="true">·</span>
      <span :if={@ignored > 0}>
        {ngettext(
          "%{number} target set aside by the lock",
          "%{number} targets set aside by the lock",
          @ignored,
          number: Format.number(@ignored)
        )}
      </span>
    </.link>
    """
  end

  ## The pages of a form

  # New secret: its name, then the Values choice, one value or several, each with a value
  # ID. The choice shows the fields of one or of the other, and "Add another value" adds a
  # row, in the browser alone (the `SecretValues` hook, assets/js/hooks/secret_values.js):
  # nothing is sent before Save, and the fields of the choice not taken are not sent then.
  defp form_page(%{act: :new_secret} = assigns) do
    assigns =
      assign(assigns,
        several: assigns.values_kind == "several",
        full: length(assigns.value_rows) >= Secrets.max_values()
      )

    ~H"""
    <.form
      for={@form}
      id="secret-form"
      phx-submit="create_secret"
      phx-hook="SecretValues"
      data-refused-saves={@refused_saves}
      class="grid gap-4"
      novalidate
    >
      <.input
        field={@form[:name]}
        label={gettext("Name")}
        placeholder="FORGE_TOKEN"
        hint={gettext("Letters, digits and _, starting with a letter or _.")}
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
        phx-mounted={JS.focus()}
      />
      <%!-- The choice, as `input/1` draws a radio group, described by the error on the
      values as a whole, which shows under their rows. --%>
      <fieldset
        id="secret_values_kind"
        class="fieldset"
        aria-invalid={@values_errors != [] && "true"}
        aria-describedby={values_error_ids(@values_errors)}
      >
        <legend class="mb-1 text-[13px]/[18px] font-medium">{gettext("Values")}</legend>
        <label
          :for={
            {{words, kind}, index} <-
              Enum.with_index([
                {gettext("One value"), "one"},
                {gettext("Several values, each with a value ID"), "several"}
              ])
          }
          for={"secret_values_kind-#{index}"}
          class="inline-flex w-fit cursor-pointer items-center gap-2 text-[13.5px]/5 max-md:min-h-10"
        >
          <input
            type="radio"
            id={"secret_values_kind-#{index}"}
            name="secret[values_kind]"
            value={kind}
            checked={@values_kind == kind}
            class="radio radio-sm radio-primary"
          />
          {words}
        </label>
      </fieldset>
      <div id="secret-one-value" class="grid gap-4" hidden={@several}>
        <.value_field form={@form} disabled={@several} />
      </div>
      <div
        id="secret-several-values"
        class="grid gap-4"
        hidden={!@several}
        data-max={Secrets.max_values()}
        data-legend={gettext("Value %{number}", number: "__NUMBER__")}
        data-remove={gettext("Remove value %{number}", number: "__NUMBER__")}
      >
        <ol id="secret-values" class="grid gap-4">
          <.value_row :for={row <- @value_rows} {row} disabled={!@several} />
        </ol>
        <template id="secret-value-template">
          <.value_row index="__INDEX__" number="__NUMBER__" removable template />
        </template>
        <p
          :for={{message, id} <- Enum.zip(@values_errors, values_error_id_list(@values_errors))}
          id={id}
          class="flex items-center gap-1.5 text-[12.5px]/[18px] text-error"
        >
          <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />{message}
        </p>
        <div class="flex flex-wrap items-center gap-3">
          <.button id="secret-add-value" type="button" data-add-value disabled={@full}>
            <.icon name="hero-plus-micro" class="size-4" />{gettext("Add another value")}
          </.button>
          <p
            id="secret-values-full"
            class="text-[12.5px]/[18px] text-muted"
            hidden={!@full or @values_errors != []}
          >
            {gettext("A secret holds at most %{number} values.",
              number: Format.number(Secrets.max_values())
            )}
          </p>
        </div>
      </div>
      <.input field={@form[:note]} label={gettext("What it is for")} optional autocomplete="off" />
      <SecretHosts.hosts_part :if={@package_shown} hosts={@package} errors={@package_errors} />
      <.page_form_foot
        id="secret-save"
        cancel={list_path(@current_scope, :secrets, @query)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Save secret")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  # A secret's name, what it is for and its hosts: its values stay as they are.
  defp form_page(%{act: :edit_secret} = assigns) do
    ~H"""
    <.form for={@form} id="secret-form" phx-submit="update_secret" class="grid gap-4" novalidate>
      <.input
        field={@form[:name]}
        label={gettext("Name")}
        hint={gettext("Letters, digits and _, starting with a letter or _.")}
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
        phx-mounted={JS.focus()}
      />
      <.input field={@form[:note]} label={gettext("What it is for")} optional autocomplete="off" />
      <SecretHosts.hosts_part :if={@package_shown} hosts={@package} errors={@package_errors} />
      <.page_form_foot
        id="secret-save"
        cancel={list_path(@current_scope, :secrets, @query)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Save")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  defp form_page(%{act: :add_value} = assigns) do
    assigns =
      assign(assigns, :unnamed, Enum.any?(assigns.secret.values, &is_nil(&1.value_id)))

    ~H"""
    <.form for={@form} id="secret-form" phx-submit="add_value" class="grid gap-4" novalidate>
      <.input
        :if={@unnamed}
        field={@form[:first_value_id]}
        label={gettext("Value ID of the value it holds now")}
        placeholder="main-app"
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
        phx-mounted={JS.focus()}
      />
      <.input
        field={@form[:value_id]}
        label={gettext("Value ID of the new value")}
        placeholder="bot-app"
        hint={gettext("Lowercase letters, digits, ., _ and -.")}
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
        phx-mounted={!@unnamed && JS.focus()}
      />
      <.value_field form={@form} />
      <.page_form_foot
        id="secret-save"
        cancel={list_path(@current_scope, :secrets, @query)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Add value")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  defp form_page(%{act: :change_value} = assigns) do
    ~H"""
    <.form for={@form} id="secret-form" phx-submit="set_value" class="grid gap-4" novalidate>
      <ModelKeyComponents.sign_in_with_chatgpt
        :if={Login.provider?(@provider)}
        id="secret-sign-in"
        device={@device}
        errors={ModelKeyDevice.errors(@form[:value])}
      />
      <.value_field :if={!Login.provider?(@provider)} form={@form} label={gettext("New value")} focus />
      <ModelKeyComponents.settings_fields
        :if={@key_form}
        form={@key_form}
        errors={@key_errors}
        subscription={@subscription}
        limit_windows={@limit_windows}
      />
      <.page_form_foot
        id="secret-save"
        cancel={list_path(@current_scope, :secrets, @query)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Change value")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  defp form_page(%{act: :rename_value} = assigns) do
    ~H"""
    <.form for={@form} id="secret-form" phx-submit="rename_value" class="grid gap-4" novalidate>
      <.input
        field={@form[:value_id]}
        label={gettext("Value ID")}
        hint={gettext("Lowercase letters, digits, ., _ and -.")}
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
        phx-mounted={JS.focus()}
      />
      <.page_form_foot
        id="secret-save"
        cancel={list_path(@current_scope, :secrets, @query)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Rename value")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  defp form_page(%{act: :new_variable} = assigns) do
    ~H"""
    <.form
      for={@form}
      id="variable-form"
      phx-change="validate_variable"
      phx-submit="create_variable"
      class="grid gap-4"
      novalidate
    >
      <%!-- The name's hint is drawn here, as the input draws one, so that the deny-list
           warning describes the field too while it shows: the input writes its own
           aria-describedby from a hint it is given, before one passed to it, and a browser
           keeps the first. While the field shows an error, the error describes it, and
           the hint goes, as in the input. --%>
      <div class="grid gap-1.5">
        <.input
          field={@form[:name]}
          label={gettext("Name")}
          placeholder={gettext("API_URL")}
          aria-describedby={name_described(@form[:name], @warning)}
          autocomplete="off"
          spellcheck="false"
          class="font-mono"
          phx-mounted={JS.focus()}
        />
        <p
          :if={!errors_shown?(@form[:name])}
          id={"#{@form[:name].id}-hint"}
          class="text-[12.5px]/[18px] text-muted"
        >
          {gettext("Letters, digits and _, starting with a letter or _.")}
        </p>
      </div>
      <.notice :if={@warning} kind={:warning}>
        <span id="variable-warning">{@warning}</span>
      </.notice>
      <.input
        field={@form[:value]}
        label={gettext("Value")}
        placeholder={gettext("https://api.example.com")}
        hint={gettext("Plain text on one line, shown to every member.")}
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
      />
      <.input
        :if={!@target}
        field={@form[:locked]}
        type="checkbox"
        label={gettext("Locked: no target may override it")}
      />
      <.page_form_foot
        id="variable-save"
        cancel={list_path(@current_scope, :variables, @query, @target)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Save variable")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  defp form_page(%{act: :change_variable} = assigns) do
    ~H"""
    <.form for={@form} id="variable-form" phx-submit="change_variable" class="grid gap-4" novalidate>
      <.input
        field={@form[:value]}
        label={gettext("Value")}
        hint={gettext("Plain text on one line, shown to every member.")}
        autocomplete="off"
        spellcheck="false"
        class="font-mono"
        phx-mounted={JS.focus()}
      />
      <.page_form_foot
        id="variable-save"
        cancel={list_path(@current_scope, :variables, @query, @target)}
        cancel_by="patch"
      >
        <.button variant="primary" type="submit" loading_text={gettext("Saving")}>
          {gettext("Change value")}
        </.button>
      </.page_form_foot>
    </.form>
    """
  end

  # The targets of a variable: a page of the section too, to read.
  defp form_page(%{act: :variable_targets} = assigns) do
    targets = Map.get(assigns.targets, String.downcase(assigns.variable.name), [])
    q = String.downcase(assigns.target_q)

    assigns =
      assign(assigns,
        all: targets,
        listed:
          Enum.filter(targets, &(q == "" or String.contains?(String.downcase(&1.target.path), q))),
        shared: shared_paths(assigns.targets)
      )

    ~H"""
    <.list_search
      :if={length(@all) > find_from()}
      id="variable-targets-search"
      value={@target_q}
      label={gettext("Find a target")}
      change="find_target"
    />
    <p :if={@all == []} class="text-muted">{gettext("No target overrides this variable.")}</p>
    <.table
      :if={@all != []}
      id="variable-targets"
      label={gettext("Targets")}
      rows={@listed}
      row_id={&"variable-target-#{&1.target.id}"}
    >
      <:col :let={%{target: target}} label={gettext("Target")} kind="title">
        <.link
          navigate={ApiaryWeb.TargetComponents.target_path(@current_scope, target)}
          class="hover:underline"
        >
          <.target_name system={target.system} path={target.path} shared={@shared} class="q-cut" />
        </.link>
      </:col>
      <:col :let={%{state: state}} label={gettext("Its value")}>
        <span class="q-parts">
          {if state == :own,
            do: gettext("Overrides the workspace's value"),
            else: gettext("Its value set aside by the lock")}
        </span>
      </:col>
    </.table>
    <SettingsComponents.save id="variable-targets-foot">
      <.button patch={list_path(@current_scope, :variables, @query)}>
        {gettext("Back to the variables")}
      </.button>
    </SettingsComponents.save>
    """
  end

  # What a value is called: a model key by its name (`Identity.display_name/2`), a value of
  # any other secret by its value id.
  defp value_name(identities, %Value{} = value) do
    case Map.fetch(identities, value.id) do
      {:ok, line} -> Identity.display_name(value, line)
      :error -> value.value_id
    end
  end

  # The page's title, the act and what it acts on.
  defp form_title(%{act: :new_secret}), do: gettext("New secret")

  defp form_title(%{act: :edit_secret, secret: secret}),
    do: gettext("Edit the name and note of %{name}", name: secret.name)

  defp form_title(%{act: :add_value, secret: secret}),
    do: gettext("Add a value to %{name}", name: secret.name)

  defp form_title(%{act: :change_value, secret: secret, value: %Value{value_id: nil}}),
    do: gettext("Change the value of %{name}", name: secret.name)

  defp form_title(%{act: :change_value, secret: secret, value: value, identities: identities}),
    do:
      gettext("Change %{value} of %{name}",
        value: value_name(identities, value),
        name: secret.name
      )

  defp form_title(%{act: :rename_value, secret: secret, value: value}),
    do: gettext("Rename %{value_id} of %{name}", value_id: value.value_id, name: secret.name)

  defp form_title(%{act: :new_variable}), do: gettext("New variable")

  defp form_title(%{act: :change_variable, variable: variable}),
    do: gettext("Change the value of %{name}", name: variable.name)

  defp form_title(%{act: :variable_targets, variable: variable}),
    do: gettext("Targets that set %{name}", name: variable.name)

  # The breadcrumb's last segment: the act alone.
  defp crumb_words(:new_secret), do: gettext("New secret")
  defp crumb_words(:edit_secret), do: gettext("Edit name and note")
  defp crumb_words(:add_value), do: gettext("Add value")
  defp crumb_words(:change_value), do: gettext("Change value")
  defp crumb_words(:rename_value), do: gettext("Rename value")
  defp crumb_words(:new_variable), do: gettext("New variable")
  defp crumb_words(:change_variable), do: gettext("Change value")
  defp crumb_words(:variable_targets), do: gettext("Targets")

  # The one sentence under the title: what the page does, where it says more than the
  # title. Nothing here says a run is given what the page holds: none is.
  defp form_sentence(%{act: :new_secret}), do: secret_sentence()

  defp form_sentence(%{act: :edit_secret}),
    do: gettext("Its values stay as they are; only its name and what it is for change.")

  defp form_sentence(%{act: :add_value}),
    do: gettext("A secret with several values names each one with a value ID.")

  defp form_sentence(%{act: :change_value}),
    do: gettext("The value it holds now is not shown.")

  defp form_sentence(%{act: :rename_value}),
    do: gettext("The value stays as it is; only its value ID changes.")

  defp form_sentence(%{act: :new_variable}), do: variable_sentence()

  defp form_sentence(%{act: :change_variable}), do: nil

  defp form_sentence(%{act: :variable_targets, variable: variable}),
    do:
      gettext(
        "The targets that override %{name}, and those whose override its lock sets aside.",
        name: variable.name
      )

  # What a secret and a variable are, on the empty view and on the page that makes one.
  defp secret_sentence,
    do:
      gettext(
        "A secret holds one value, such as a token, or several under one name, such as one per app. Once a value is saved, nobody sees it again."
      )

  defp variable_sentence,
    do: gettext("A variable is a named plain value.")

  ## The confirmations in place

  # The row of the secrets that asks to confirm: a secret's, or one of its values'.
  defp secret_confirming(:delete_secret, %Secret{} = secret, _value, identities),
    do: row_id({:secret, secret}, identities)

  defp secret_confirming(:delete_value, %Secret{} = secret, %Value{} = value, identities),
    do: row_id({:value, secret, value}, identities)

  defp secret_confirming(act, %Secret{} = secret, _value, identities)
       when act in [:lock_secret, :unlock_secret],
       do: row_id({:secret, secret}, identities)

  defp secret_confirming(_act, _secret, _value, _identities), do: nil

  # The targets that set a secret's name too, as the variables' (`targets_of/1`).
  defp secret_targets({:secret, secret}, targets),
    do: Map.get(targets, String.downcase(secret.name), [])

  defp secret_targets(_row, _targets), do: []

  attr :act, :atom, default: nil
  attr :row, :any, required: true
  attr :identities, :map, default: %{}, doc: "the identity line of each model key, by row id"
  attr :refusal, :string, default: nil, doc: "why the context refused it, once it did"
  attr :targets, :list, default: [], doc: "the targets that set the secret's name too"
  attr :cancel, :string, required: true

  # Lock and Unlock act at once from the row's menu; their paths, which must not act as
  # they open, ask first, in the variables' words.
  defp secret_confirm(%{act: act, row: {:secret, secret}} = assigns)
       when act in [:lock_secret, :unlock_secret] do
    assigns = assign(assigns, :secret, secret)

    ~H"""
    <.lock_confirm
      id={"secret-#{@secret.public_id}-confirm"}
      lock={@act == :lock_secret}
      name={@secret.name}
      targets={@targets}
      refusal={@refusal}
      refusal_id="secret-refused"
      event={Atom.to_string(@act)}
      cancel={@cancel}
    />
    """
  end

  defp secret_confirm(%{row: {:secret, secret}} = assigns) do
    assigns = assign(assigns, :secret, secret)

    ~H"""
    <.inline_confirm
      id={"secret-#{@secret.public_id}-confirm"}
      question={gettext("Delete %{name}?", name: @secret.name)}
      cancel={@cancel}
    >
      {ngettext(
        "The secret and its value are deleted. This cannot be undone.",
        "The secret and its %{number} values are deleted. This cannot be undone.",
        length(@secret.values),
        number: Format.number(length(@secret.values))
      )}
      <.refusal_line id="secret-refused" refusal={@refusal} />
      <:action>
        <.button
          variant="danger"
          size="xs"
          phx-click="delete_secret"
          loading_text={gettext("Deleting")}
        >
          {gettext("Yes, delete")}
        </.button>
      </:action>
    </.inline_confirm>
    """
  end

  defp secret_confirm(%{row: {:value, secret, value}} = assigns) do
    assigns =
      assign(assigns,
        secret: secret,
        value: value,
        id: row_id(assigns.row, assigns.identities),
        shown: value_name(assigns.identities, value)
      )

    ~H"""
    <.inline_confirm
      id={"#{@id}-confirm"}
      question={gettext("Delete %{value} of %{name}?", value: @shown, name: @secret.name)}
      cancel={@cancel}
    >
      {gettext("The value is deleted, and the secret keeps its other values. This cannot be undone.")}
      <.refusal_line id="secret-refused" refusal={@refusal} />
      <:action>
        <.button
          variant="danger"
          size="xs"
          phx-click="delete_value"
          loading_text={gettext("Deleting")}
        >
          {gettext("Yes, delete")}
        </.button>
      </:action>
    </.inline_confirm>
    """
  end

  # The row of the variables that asks to confirm.
  defp variable_confirming(act, %Variable{} = variable)
       when act in [:delete_variable, :lock_variable, :unlock_variable],
       do: "variable-#{variable.id}"

  defp variable_confirming(_act, _variable), do: nil

  attr :act, :atom, required: true
  attr :variable, Variable, required: true
  attr :target, Target, default: nil, doc: "the target whose tab the page is, if any"
  attr :targets, :list, required: true, doc: "the targets that set the variable"
  attr :refusal, :string, default: nil, doc: "why the context refused it, once it did"
  attr :cancel, :string, required: true

  defp variable_confirm(%{act: :delete_variable} = assigns) do
    ~H"""
    <.inline_confirm
      id={"variable-#{@variable.id}-confirm"}
      question={gettext("Delete %{name}?", name: @variable.name)}
      cancel={@cancel}
    >
      <%!-- The workspace's value and the overrides are not a target's variable's. --%>
      <span :if={!@target}>
        {gettext(
          "The workspace's value of %{name} is deleted. A target that overrides it keeps its override. This cannot be undone.",
          name: @variable.name
        )}
      </span>
      <span :if={@target}>{gettext("This cannot be undone.")}</span>
      <.refusal_line id="variable-refused" refusal={@refusal} />
      <:action>
        <.button
          variant="danger"
          size="xs"
          phx-click="delete_variable"
          loading_text={gettext("Deleting")}
        >
          {gettext("Yes, delete")}
        </.button>
      </:action>
    </.inline_confirm>
    """
  end

  # Lock and Unlock act at once from the row's menu; their paths, which must not act as
  # they open, ask first.
  defp variable_confirm(%{act: act} = assigns) when act in [:lock_variable, :unlock_variable] do
    ~H"""
    <.lock_confirm
      id={"variable-#{@variable.id}-confirm"}
      lock={@act == :lock_variable}
      name={@variable.name}
      targets={@targets}
      refusal={@refusal}
      refusal_id="variable-refused"
      event={Atom.to_string(@act)}
      cancel={@cancel}
    />
    """
  end

  attr :id, :string, required: true
  attr :lock, :boolean, required: true, doc: "a lock's question, else an unlock's"
  attr :name, :string, required: true
  attr :targets, :list, required: true, doc: "the targets that set the name too"
  attr :refusal, :string, default: nil
  attr :refusal_id, :string, required: true
  attr :event, :string, required: true, doc: "the event of its button"
  attr :cancel, :string, required: true

  # The question of a lock or an unlock of a workspace's variable or secret, on its row,
  # with what it does to the targets that set the name too.
  defp lock_confirm(%{lock: true} = assigns) do
    assigns = assign(assigns, :own, Enum.count(assigns.targets, &(&1.state == :own)))

    ~H"""
    <.inline_confirm id={@id} question={gettext("Lock %{name}?", name: @name)} cancel={@cancel}>
      {gettext("While %{name} is locked, no target may override it.", name: @name)}
      <span :if={@own > 0} id="lock-targets">
        {ngettext(
          "%{number} target overrides it now: the lock sets the override aside while it holds.",
          "%{number} targets override it now: the lock sets their overrides aside while it holds.",
          @own,
          number: Format.number(@own)
        )}
      </span>
      <.refusal_line id={@refusal_id} refusal={@refusal} />
      <:action>
        <.button variant="primary" size="xs" phx-click={@event} loading_text={gettext("Locking")}>
          {gettext("Lock")}
        </.button>
      </:action>
    </.inline_confirm>
    """
  end

  defp lock_confirm(assigns) do
    assigns = assign(assigns, :ignored, Enum.count(assigns.targets, &(&1.state == :ignored)))

    ~H"""
    <.inline_confirm id={@id} question={gettext("Unlock %{name}?", name: @name)} cancel={@cancel}>
      {gettext("Target overrides of %{name} apply again.", name: @name)}
      <span :if={@ignored > 0} id="unlock-targets">
        {ngettext(
          "%{number} target overrides it: the lock no longer sets the override aside.",
          "%{number} targets override it: the lock no longer sets their overrides aside.",
          @ignored,
          number: Format.number(@ignored)
        )}
      </span>
      <.refusal_line id={@refusal_id} refusal={@refusal} />
      <:action>
        <.button
          variant="primary"
          size="xs"
          phx-click={@event}
          loading_text={gettext("Unlocking")}
        >
          {gettext("Unlock")}
        </.button>
      </:action>
    </.inline_confirm>
    """
  end

  attr :id, :string, required: true
  attr :refusal, :string, default: nil

  # Why the context refused what a confirmation asked, under its question, in the open
  # confirmation: said as it comes, and the focus left on the button that acted.
  defp refusal_line(assigns) do
    ~H"""
    <span
      :if={@refusal}
      id={@id}
      role="alert"
      class="block font-medium text-error-soft-content"
    >
      {@refusal}
    </span>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :label, :string, default: nil
  attr :focus, :boolean, default: false, doc: "whether the field takes the focus as it mounts"
  attr :disabled, :boolean, default: false, doc: "off while its choice is not taken"

  # The value of a secret: written, sent once, and never rendered back. The field's
  # value is always empty, whatever the form holds.
  defp value_field(assigns) do
    ~H"""
    <.input
      field={@form[:value]}
      type="textarea"
      value=""
      label={@label || gettext("Value")}
      rows="4"
      hint={gettext("Stored encrypted. Nobody sees it again once it is saved.")}
      autocomplete="off"
      spellcheck="false"
      class="font-mono"
      phx-mounted={@focus && JS.focus()}
      disabled={@disabled}
    />
    """
  end

  attr :index, :any, required: true, doc: "its index among the values the form sends"
  attr :number, :any, required: true, doc: "its place among the values, from 1"
  attr :value_id, :string, default: ""
  attr :value_id_errors, :list, default: []
  attr :value_errors, :list, default: []
  attr :removable, :boolean, default: false
  attr :template, :boolean, default: false, doc: "the row the hook copies, its fields off"
  attr :disabled, :boolean, default: false, doc: "off while Several values is not chosen"

  # One value of a new secret of several: its value ID and its value, a group named by
  # its place ("Value 3", for whoever hears it), and Remove past the first two. The value
  # is written, sent once and never rendered back, as `value_field/1`'s; its value ID is
  # no secret, and a refused save shows it again.
  defp value_row(assigns) do
    ~H"""
    <li id={"secret-value-#{@index}"} data-value-row data-index={@index}>
      <fieldset class="grid gap-3 sm:grid-cols-[minmax(0,16rem)_minmax(0,1fr)_auto] sm:items-start">
        <legend class="sr-only">{gettext("Value %{number}", number: @number)}</legend>
        <.input
          id={"secret_values_#{@index}_value_id"}
          name={"secret[values][#{@index}][value_id]"}
          value={@value_id}
          label={gettext("Value ID")}
          placeholder={value_id_placeholder(@number)}
          hint={gettext("Lowercase letters, digits, ., _ and -.")}
          errors={@value_id_errors}
          autocomplete="off"
          spellcheck="false"
          class="font-mono"
          disabled={@template or @disabled}
        />
        <.input
          id={"secret_values_#{@index}_value"}
          name={"secret[values][#{@index}][value]"}
          type="textarea"
          value=""
          label={gettext("Value")}
          rows="4"
          errors={@value_errors}
          autocomplete="off"
          spellcheck="false"
          class="font-mono"
          disabled={@template or @disabled}
        />
        <.button
          :if={@removable}
          id={"secret-value-#{@index}-remove"}
          type="button"
          size="xs"
          class="sm:mt-6"
          aria-label={gettext("Remove value %{number}", number: @number)}
          data-remove-value
        >
          {gettext("Remove")}
        </.button>
      </fieldset>
    </li>
    """
  end

  defp value_id_placeholder(1), do: "main-app"
  defp value_id_placeholder(2), do: "bot-app"
  defp value_id_placeholder(_number), do: nil

  # The rows of New secret's values: two to start; after a refused save, the values it
  # sent, each with its value ID and its errors, and never its value.
  defp value_rows(changeset \\ nil)

  defp value_rows(%Ecto.Changeset{changes: %{values: [_ | _] = values}}) do
    values
    |> Enum.with_index()
    |> Enum.map(fn {value, index} ->
      %{
        index: index,
        number: index + 1,
        value_id: text((value.params || %{})["value_id"]),
        value_id_errors: translate_errors(value.errors, :value_id),
        value_errors: translate_errors(value.errors, :value),
        removable: index >= 2
      }
    end)
    |> then(&(&1 ++ blank_rows(length(&1))))
  end

  defp value_rows(_changeset), do: blank_rows(0)

  # A value ID shown again as it was sent, when it was text; anything else a request
  # could carry is not.
  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  # The ids of the errors on the values as a whole, which describe the Values choice.
  defp values_error_id_list(errors) do
    errors
    |> Enum.with_index()
    |> Enum.map(fn
      {_error, 0} -> "secret-values-error"
      {_error, i} -> "secret-values-error-#{i + 1}"
    end)
  end

  defp values_error_ids([]), do: nil
  defp values_error_ids(errors), do: Enum.join(values_error_id_list(errors), " ")

  # Blank rows after `count`, up to two.
  defp blank_rows(count) when count >= 2, do: []

  defp blank_rows(count),
    do: for(index <- count..1//1, do: %{index: index, number: index + 1, removable: false})

  defp find_from, do: @find_from

  # The paths that are on more than one system among the repositories the page names.
  defp shared_paths(targets) do
    targets
    |> Map.values()
    |> List.flatten()
    |> Enum.map(& &1.target)
    |> Enum.uniq_by(& &1.id)
    |> Enum.group_by(& &1.path)
    |> Enum.filter(fn {_path, same} -> length(same) > 1 end)
    |> MapSet.new(&elem(&1, 0))
  end

  ## Words

  defp sort_words(:name), do: gettext("Name")
  defp sort_words(:changed), do: gettext("Recently changed")

  defp token_words({:values, :one}), do: gettext("One value")
  defp token_words({:values, :several}), do: gettext("Several values")
  defp token_words({:lock, :yes}), do: gettext("Locked")
  defp token_words({:lock, :no}), do: gettext("Not locked")
  defp token_words({:targets, :own}), do: gettext("Set by a target too")

  # A name on Forager's deny list, which the context saves: warned, and so is an `AGENT_`
  # name whose name without the prefix is on it. A run is given no variable of either
  # (`Apiary.Variables.for_run/2`); the words say where the name is.
  defp warned?(name) when is_binary(name), do: listed?(name) or Agent.left_out?(name)
  defp warned?(_name), do: false

  defp listed?(name), do: Denied.left_out?(name) and not Denied.refused?(name)

  defp warning(name) when is_binary(name) do
    cond do
      Agent.left_out?(name) ->
        gettext(
          "%{stripped} is on the list of names that no run receives, so no run receives %{name}.",
          stripped: Agent.name(name),
          name: name
        )

      listed?(name) ->
        gettext("%{name} is on the list of names that no run receives.", name: name)

      true ->
        nil
    end
  end

  defp warning(_name), do: nil

  # What describes New variable's name field: its hint, and the warning while it shows;
  # nothing of ours while the field shows an error, which the input says is what describes
  # it.
  defp name_described(field, warning) do
    unless errors_shown?(field),
      do: Enum.join(["#{field.id}-hint" | List.wrap(warning && "variable-warning")], " ")
  end

  # Whether the input shows the field's errors (`CoreComponents.input/1`): once it is used.
  defp errors_shown?(field), do: field.errors != [] and Phoenix.Component.used_input?(field)

  ## Paths

  # A view's list, the section's, or a target's tab for the variables of `target`.
  defp list_path(scope, view, %Query{} = query, target \\ nil) do
    base =
      case {view, target} do
        {:secrets, target} -> secrets_path(scope, target)
        {:variables, nil} -> ~p"/#{scope.organisation}/#{scope.workspace}/settings/variables"
        {:variables, %Target{}} -> target_path(scope, target, ["variables"])
      end

    case Query.to_params(query) do
      [] -> base
      params -> base <> "?" <> URI.encode_query(params)
    end
  end

  # The path of the secrets' list, the section's or the tab's of `target`, and of a page
  # or a confirmation under it, by its segments.
  defp secrets_path(scope, target, segments \\ [])

  defp secrets_path(scope, nil, segments) do
    base = ~p"/#{scope.organisation}/#{scope.workspace}/settings/secrets"

    Enum.join(
      [base | Enum.map(segments, &URI.encode(&1, fn c -> URI.char_unreserved?(c) end))],
      "/"
    )
  end

  defp secrets_path(scope, %Target{} = target, segments),
    do: target_path(scope, target, ["secrets" | segments])

  defp secret_path(scope, target, secret, act),
    do: secrets_path(scope, target, [secret.public_id, secret_segment(act)])

  defp secret_segment(:change_value), do: "change-value"
  defp secret_segment(:add_value), do: "add-value"
  defp secret_segment(act), do: Atom.to_string(act)

  # The segment of a value's address: the row id of a model key, whose name is changed on
  # Edit key, else the value id of an ordinary secret's value.
  defp value_segment(%Value{id: id}, true), do: id
  defp value_segment(%Value{value_id: value_id}, false), do: value_id

  defp value_path(scope, target, secret, value, act, key?),
    do:
      secrets_path(scope, target, [
        secret.public_id,
        "values",
        value_segment(value, key?),
        Atom.to_string(act)
      ])

  defp new_variable_path(scope, nil),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/settings/variables/new"

  defp new_variable_path(scope, %Target{} = target),
    do: target_path(scope, target, ["variables", "new"])

  # A variable's page or confirmation, the section's, or the tab's of `target`.
  defp variable_path(scope, nil, variable, :targets),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/settings/variables/#{variable.id}/targets"

  defp variable_path(scope, nil, variable, :change),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/settings/variables/#{variable.id}/change"

  defp variable_path(scope, nil, variable, :delete),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/settings/variables/#{variable.id}/delete"

  defp variable_path(scope, %Target{} = target, variable, act) when act in [:change, :delete],
    do: target_path(scope, target, ["variables", variable.id, Atom.to_string(act)])

  ## Mount and the paths of the pages and the confirmations

  @impl true
  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope
    target = target(scope, params)

    socket =
      socket
      |> ModelKeyDevice.attach()
      |> assign(
        target: target,
        page_title:
          SettingsComponents.page_title(scope, :workspace, [gettext("Secrets and variables")]),
        sections: SettingsComponents.sections(scope, :workspace),
        query: %Query{},
        switched: false,
        act: nil,
        secret: nil,
        provider: nil,
        value: nil,
        variable: nil,
        form: nil,
        key_form: nil,
        key_errors: %{},
        subscription: false,
        limit_windows: [],
        warning: nil,
        refusal: nil,
        target_q: "",
        package: SecretHosts.fields(nil),
        package_errors: %{}
      )
      |> mays()
      |> framed(target)

    case read(scope, target) do
      {:ok, data} -> {:ok, assign(socket, data)}
      {:error, _reason} -> raise ApiaryWeb.NotFound
    end
  end

  # The target of a target's tab, by its public id: an id the workspace does not have is
  # not found, as on the target's page. None on the section.
  defp target(scope, %{"target_id" => public_id}) do
    case Apiary.Targets.get_by_public_id(scope, public_id) do
      %Target{} = target -> target
      nil -> raise Ecto.NoResultsError, queryable: Target
    end
  end

  defp target(_scope, _params), do: nil

  # A target's tab shows the target's header and tabs (`ApiaryWeb.TargetLive.Show.frame/3`).
  defp framed(socket, nil), do: socket

  defp framed(socket, %Target{} = target) do
    scope = socket.assigns.current_scope

    TargetLive.Show.frame(
      socket,
      target,
      Access.can?(scope, :"security_policy.read", scope.workspace)
    )
  end

  defp mays(socket) do
    %{current_scope: scope} = socket.assigns

    target = socket.assigns.target

    assign(socket,
      may_write: Access.can?(scope, :"secret.write", target || scope.workspace),
      may_write_keys: Access.can?(scope, :"provider.write", scope.organisation),
      may_edit: Access.can?(scope, :"variable.edit", target || scope.workspace),
      # The hosts part, its mark and the Secrets tab's line of what a run receives: with
      # the `factory` feature, beside the page's `secrets`.
      package_shown: Apiary.Features.visible?(scope, :factory)
    )
  end

  # Everything the two views show, read again after every change. The secrets are the
  # workspace's, then the keys of its model providers; `keys` has each provider by its
  # keys' secret's row id. A target's tab reads the target's secrets and variables alone.
  defp read(scope, %Target{} = target) do
    with {:ok, secrets} <- Secrets.list_secrets(scope, target),
         {:ok, uses} <- Secrets.list_uses(scope, secrets),
         {:ok, variables} <- Variables.list_variables(scope, target) do
      {:ok,
       %{
         secrets: secrets,
         keys: %{},
         identities: %{},
         uses: uses,
         variables: variables,
         resolution: nil,
         targets: %{},
         people: people(secrets, variables)
       }}
    end
  end

  defp read(scope, nil) do
    keys = provider_keys(scope)

    with {:ok, secrets} <- Secrets.list_secrets(scope),
         secrets = secrets ++ Enum.map(keys, & &1.secret),
         {:ok, uses} <- Secrets.list_uses(scope, secrets),
         {:ok, variables} <- Variables.list_variables(scope, :workspace),
         {:ok, resolution} <- Variables.resolve(scope, :workspace),
         {:ok, targets} <- Variables.repository_overrides(scope) do
      {:ok,
       %{
         secrets: secrets,
         keys: Map.new(keys, &{&1.secret.id, &1.provider}),
         identities:
           Enum.reduce(keys, %{}, &Map.merge(&2, Identity.lines(&1.provider, &1.secret.values))),
         uses: uses,
         variables: variables,
         resolution: resolution,
         targets: targets,
         people: people(secrets, variables)
       }}
    end
  end

  # The keys of the workspace's model providers; none where the features `factory` and
  # `secrets` are not both shown to the scope.
  defp provider_keys(scope) do
    case Secrets.list_provider_keys(scope, :workspace) do
      {:ok, keys} -> keys
      {:error, _reason} -> []
    end
  end

  # user id => email, of the accounts that changed a secret, a value or a variable, read
  # in one query (`ApiaryWeb.People.accounts/1`).
  defp people(secrets, variables) do
    secrets
    |> Enum.flat_map(fn secret ->
      [secret.updated_by_id | Enum.map(secret.values, & &1.updated_by_id)]
    end)
    |> Enum.concat(Enum.map(variables, & &1.updated_by_id))
    |> People.accounts()
  end

  defp reload(socket) do
    case read(socket.assigns.current_scope, socket.assigns.target) do
      {:ok, data} -> assign(socket, data)
      {:error, _reason} -> reload_scope(socket)
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    action = socket.assigns.live_action
    view = if(action in [:secrets | @secret_acts], do: :secrets, else: :variables)

    # A switch from one tab to the other, which the status line says; not a page's
    # first view, nor a return from a page of the same tab.
    switched =
      action in [:secrets, :variables] and socket.assigns[:view] not in [nil, view]

    socket =
      socket
      |> ModelKeyDevice.for_provider(nil)
      |> assign(view: view, switched: switched)
      |> assign(
        act: nil,
        secret: nil,
        provider: nil,
        value: nil,
        variable: nil,
        form: nil,
        key_form: nil,
        key_errors: %{},
        limit_windows: [],
        warning: nil,
        refusal: nil,
        package: SecretHosts.fields(nil),
        package_errors: %{}
      )

    socket =
      if action in [:secrets, :variables],
        do: assign(socket, :query, Query.from_params(params)),
        else: socket

    {:noreply, socket |> open(action, params) |> titled()}
  end

  # The browser's title, the most specific first (`SettingsComponents.page_title/3`): a
  # page of a form is named by its act, the Secrets tab by the section, the Variables tab
  # by the tab and the section.
  defp titled(socket),
    do: assign(socket, :page_title, title_of(socket.assigns))

  # A target's tab: the page or the tab, then the target, as its Policy tab.
  defp title_of(%{target: %Target{} = target, shared: shared} = assigns) do
    page =
      if(assigns.act in @pages, do: form_title(assigns), else: gettext("Secrets and variables"))

    Enum.join([page, target_label(target.system, target.path, shared)], " · ")
  end

  defp title_of(%{act: act} = assigns) when act in @pages,
    do: SettingsComponents.page_title(assigns.current_scope, :workspace, [form_title(assigns)])

  defp title_of(%{view: :variables} = assigns),
    do:
      SettingsComponents.page_title(assigns.current_scope, :workspace, [
        gettext("Variables"),
        gettext("Secrets and variables")
      ])

  defp title_of(assigns),
    do:
      SettingsComponents.page_title(assigns.current_scope, :workspace, [
        gettext("Secrets and variables")
      ])

  defp open(socket, action, _params) when action in [:secrets, :variables], do: socket

  defp open(socket, :new_secret, _params) do
    if socket.assigns.may_write,
      do:
        assign(socket,
          act: :new_secret,
          form: secret_form(fresh(Secrets.change_secret(%Secret{}))),
          values_kind: "one",
          value_rows: value_rows(),
          values_errors: [],
          refused_saves: 0
        ),
      else: refused(socket, :"secret.write")
  end

  # A model provider's keys keep their name: no edit of it.
  defp open(socket, :edit_secret, %{"id" => id}) do
    with_secret(
      socket,
      id,
      nil,
      fn socket, secret, _value ->
        assign(socket,
          act: :edit_secret,
          secret: secret,
          form: secret_form(fresh(Secrets.change_secret(secret))),
          package: SecretHosts.fields(secret.package_source)
        )
      end,
      false
    )
  end

  # Add value and Rename value are for ordinary secrets: a model provider's secret is not
  # found by these paths, as its keys are added on New model provider key, and a key's name
  # is set there and on Edit key.
  defp open(socket, :add_value, %{"id" => id}) do
    with_secret(
      socket,
      id,
      nil,
      fn socket, secret, _value ->
        assign(socket,
          act: :add_value,
          secret: secret,
          form: value_form(Ecto.Changeset.change(%Value{}))
        )
      end,
      false
    )
  end

  defp open(socket, :change_value, %{"id" => id} = params) do
    with_secret(socket, id, {:value, params["value_id"]}, fn socket, secret, value ->
      socket
      |> assign(
        act: :change_value,
        secret: secret,
        value: value,
        form: value_form(Ecto.Changeset.change(%Value{}))
      )
      |> key_settings(value)
    end)
  end

  defp open(socket, :rename_value, %{"id" => id, "value_id" => value_id}) do
    with_secret(
      socket,
      id,
      {:value, value_id},
      fn socket, secret, value ->
        assign(socket,
          act: :rename_value,
          secret: secret,
          value: value,
          form: value_form(Ecto.Changeset.change(value))
        )
      end,
      false
    )
  end

  defp open(socket, :delete_value, %{"id" => id, "value_id" => value_id}) do
    with_secret(socket, id, {:value, value_id}, fn socket, secret, value ->
      if length(secret.values) > 1,
        do: assign(socket, act: :delete_value, secret: secret, value: value),
        else: back(socket, :error, last_value(secret))
    end)
  end

  defp open(socket, action, %{"id" => id}) when action in [:lock_secret, :unlock_secret] do
    with_secret(
      socket,
      id,
      nil,
      fn socket, secret, _value ->
        # Locked or unlocked already: the list says so, and there is nothing to confirm.
        if secret.locked == (action == :lock_secret),
          do:
            push_patch(socket,
              to: list_path(socket.assigns.current_scope, :secrets, socket.assigns.query)
            ),
          else: assign(socket, act: action, secret: secret)
      end,
      false
    )
  end

  defp open(socket, :delete_secret, %{"id" => id}) do
    with_secret(socket, id, nil, fn socket, secret, _value ->
      assign(socket, act: :delete_secret, secret: secret)
    end)
  end

  defp open(socket, :new_variable, _params) do
    if socket.assigns.may_edit,
      do:
        assign(socket,
          act: :new_variable,
          form: variable_form(fresh(Variables.change_variable(%Variable{})))
        ),
      else: refused(socket, :"variable.edit")
  end

  defp open(socket, :variable_targets, %{"id" => id}) do
    with_variable(socket, id, :read, fn socket, variable ->
      assign(socket, act: :variable_targets, variable: variable, target_q: "")
    end)
  end

  defp open(socket, :change_variable, %{"id" => id}) do
    with_variable(socket, id, :edit, fn socket, variable ->
      assign(socket,
        act: :change_variable,
        variable: variable,
        form: variable_form(fresh(Variables.change_variable(variable)))
      )
    end)
  end

  defp open(socket, action, %{"id" => id}) when action in [:lock_variable, :unlock_variable] do
    with_variable(socket, id, :edit, fn socket, variable ->
      # Locked or unlocked already: the list says so, and there is nothing to confirm.
      if variable.locked == (action == :lock_variable),
        do:
          push_patch(socket,
            to:
              list_path(
                socket.assigns.current_scope,
                :variables,
                socket.assigns.query,
                socket.assigns.target
              )
          ),
        else: assign(socket, act: action, variable: variable)
    end)
  end

  defp open(socket, :delete_variable, %{"id" => id}) do
    with_variable(socket, id, :edit, fn socket, variable ->
      assign(socket, act: :delete_variable, variable: variable)
    end)
  end

  # A model provider's key has its settings too, Resets, Pause for and, for a provider
  # with limit windows, Use up to (`ApiaryWeb.ModelKeyComponents`), in the same form:
  # those `value` has, none for a new key. Another secret's value has none.
  defp key_settings(%{assigns: %{provider: %Connection{} = provider}} = socket, value) do
    subscription = ModelKeyComponents.subscription?(provider)
    setting = value && ModelKeys.setting(value.id)
    params = ModelKeyComponents.params(setting, socket.assigns.current_scope, subscription)

    socket
    |> ModelKeyDevice.for_provider(Login.provider?(provider) && provider.provider_kind)
    |> assign(
      key_form: key_form(params),
      key_errors: %{},
      subscription: subscription,
      limit_windows: ModelKeys.limit_windows(provider)
    )
  end

  defp key_settings(socket, _value), do: socket

  defp key_form(params),
    do: params |> Map.take(ModelKeyComponents.fields()) |> to_form(as: "secret_value")

  # The secret of the path, read as the reader sees it, and the value it names: `nil` for
  # none, `{:value, nil}` for the secret's one value without a value id. With `keys`, a
  # model provider's keys too, its provider assigned as `provider`, changed by one who may
  # `provider.write`.
  defp with_secret(socket, id, which, fun, keys \\ true) do
    %{current_scope: scope, target: target} = socket.assigns

    with {:ok, secret, provider} <- secret_of(scope, target, id, keys),
         action = if(provider, do: :"provider.write", else: :"secret.write"),
         true <- may_change?(scope, secret, provider) || {:refused, action},
         {:ok, value} <- value_of(secret, which, provider) do
      fun.(assign(socket, :provider, provider), secret, value)
    else
      {:refused, action} ->
        refused(socket, action)

      {:error, :no_value, secret} ->
        back(socket, :error, value_gone(secret))

      {:error, :forbidden} ->
        unauthorized(socket, :"secret.write")

      {:error, _not_found} ->
        back(socket, :error, gettext("That secret is no longer in this workspace."))
    end
  end

  # The workspace's secret `id`, with nil, or, with `keys`, a model provider's keys with
  # their provider; on a target's tab, the target's secret alone.
  defp secret_of(scope, %Target{} = target, id, _keys) do
    with {:ok, secret} <- Secrets.get_secret(scope, id, target), do: {:ok, secret, nil}
  end

  defp secret_of(scope, nil, id, keys) do
    case Secrets.get_secret(scope, id) do
      {:ok, secret} -> {:ok, secret, nil}
      {:error, :not_found} when keys -> key_of(scope, id)
      {:error, reason} -> {:error, reason}
    end
  end

  defp key_of(scope, id) do
    case Enum.find(provider_keys(scope), &(&1.secret.public_id == id)) do
      %{secret: secret, provider: provider} -> {:ok, secret, provider}
      nil -> {:error, :not_found}
    end
  end

  defp may_change?(scope, secret, nil), do: Access.can?(scope, :"secret.write", secret)

  defp may_change?(scope, _secret, %Connection{}),
    do: Access.can?(scope, :"provider.write", scope.organisation)

  defp value_of(_secret, nil, _provider), do: {:ok, nil}

  # A model key is named by its row id in the address, any other value by its value id.
  defp value_of(secret, {:value, key_id}, %Connection{}) do
    with {:ok, row_id} <- Ecto.UUID.cast(key_id),
         %Value{} = value <- Enum.find(secret.values, &(&1.id == row_id)) do
      {:ok, value}
    else
      _none -> {:error, :no_value, secret}
    end
  end

  defp value_of(secret, {:value, value_id}, nil) do
    case Enum.find(secret.values, &(&1.value_id == value_id)) do
      %Value{} = value -> {:ok, value}
      nil -> {:error, :no_value, secret}
    end
  end

  # The variable of the path, the workspace's on the section and the target's on a
  # target's tab. Another level's is not the page's, and is answered as one that is gone.
  defp with_variable(socket, id, need, fun) do
    scope = socket.assigns.current_scope
    level = socket.assigns.target && socket.assigns.target.id

    with {:ok, %Variable{target_id: ^level} = variable} <- Variables.get_variable(scope, id),
         true <- need == :read || Access.can?(scope, :"variable.edit", variable) || :refused do
      fun.(socket, variable)
    else
      :refused ->
        refused(socket, :"variable.edit")

      {:error, :forbidden} ->
        unauthorized(socket, :"variable.edit")

      _gone ->
        back(socket, :error, gettext("That variable is no longer in this workspace."), :variables)
    end
  end

  ## Events

  # An event the page's controls never send is refused in silence, before any clause
  # reads it (`sent?/2`): the page stays up, so no crash report prints the event, and a
  # secret's value in it with the rest of its terms.
  @impl true
  # The pin of a target's header, on its tab (`ApiaryWeb.TargetLive.Show.pin/1`).
  def handle_event("target_pin", _params, %{assigns: %{target: %Target{}}} = socket),
    do: {:noreply, TargetLive.Show.pin(socket)}

  def handle_event(event, params, socket) do
    if sent?(event, params), do: handle(event, params, socket), else: {:noreply, socket}
  end

  # The facts of a target's header, read in the background (`TargetLive.Show.frame/3`).
  @impl true
  def handle_async(:target_summary, {:ok, summary}, socket),
    do: {:noreply, assign(socket, :facts, summary)}

  def handle_async(:target_summary, {:exit, _reason}, socket), do: {:noreply, socket}

  # Whether an event and its parameters are what the page's controls send: a form's
  # fields, under the form's key, each a string; a search's `q`, and the `id` a row's menu
  # names, strings; a confirmation's button, nothing the page reads. So every clause
  # below, and all it calls, is given strings, as the forms give them. New secret's values
  # are a map of rows by index, each a map: a field of a row that is not text is refused
  # under its field, as `Apiary.Secrets.create_secret/3` casts it.
  defp sent?(event, %{"q" => q}) when event in ~w(find find_target), do: is_binary(q)

  defp sent?("create_secret", %{"secret" => %{} = fields}),
    do: strings?(Map.delete(fields, "values")) and rows?(fields["values"])

  defp sent?("update_secret", %{"secret" => fields}), do: strings?(fields)

  defp sent?(event, %{"secret_value" => fields})
       when event in ~w(add_value set_value rename_value),
       do: strings?(fields)

  defp sent?(event, %{"variable" => fields})
       when event in ~w(validate_variable create_variable change_variable),
       do: strings?(fields)

  defp sent?(event, %{} = params)
       when event in ~w(lock_variable unlock_variable delete_variable lock_secret unlock_secret),
       do: is_binary(Map.get(params, "id", ""))

  defp sent?(event, _params) when event in ~w(delete_value delete_secret), do: true
  defp sent?(_event, _params), do: false

  defp strings?(%{} = fields), do: Enum.all?(fields, fn {_key, field} -> is_binary(field) end)
  defp strings?(_fields), do: false

  defp rows?(nil), do: true
  defp rows?(%{} = rows), do: Enum.all?(rows, fn {_index, row} -> is_map(row) end)
  defp rows?(_rows), do: false

  # The search is the URL's `q`, sent as the reader types.
  defp handle("find", %{"q" => q}, socket) do
    query = %{socket.assigns.query | q: String.trim(q)}

    {:noreply,
     push_patch(socket,
       to:
         list_path(
           socket.assigns.current_scope,
           socket.assigns.view,
           query,
           socket.assigns.target
         ),
       replace: true
     )}
  end

  defp handle("find_target", %{"q" => q}, socket),
    do: {:noreply, assign(socket, :target_q, String.trim(q))}

  # One value, or several, each with its value ID: only the fields of the choice taken
  # are read, and a refused save shows the form again, its errors under their fields and
  # every value empty, to write again.
  defp handle("create_secret", %{"secret" => params}, socket) when is_map(params) do
    scope = socket.assigns.current_scope
    kind = if params["values_kind"] == "several", do: "several", else: "one"

    attrs =
      if kind == "several",
        do: params |> Map.take(~w(name note)) |> Map.put("values", params["values"] || %{}),
        else: Map.take(params, ~w(name note value))

    # A new secret has hosts only when Hosts has a line.
    hosts = if socket.assigns.package_shown, do: SecretHosts.attrs(params)
    attrs = if hosts, do: Map.put(attrs, "package_source", hosts), else: attrs

    case Secrets.create_secret(scope, attrs, socket.assigns.target || :workspace) do
      {:ok, secret} ->
        {:noreply, saved(socket, gettext("%{name} is saved.", name: secret.name))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> package_refused(params, changeset)
         |> assign(
           form: secret_form(changeset),
           values_kind: kind,
           value_rows: if(kind == "several", do: value_rows(changeset), else: value_rows()),
           values_errors: translate_errors(changeset.errors, :values),
           refused_saves: (socket.assigns[:refused_saves] || 0) + 1
         )}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  defp handle(
         "update_secret",
         %{"secret" => params},
         %{assigns: %{act: :edit_secret}} = socket
       )
       when is_map(params) do
    %{current_scope: scope, secret: secret} = socket.assigns
    attrs = Map.take(params, ~w(name note))

    # Where the part is shown, Hosts says what the secret is after the save: a secret with
    # the part's hosts, or with none.
    attrs =
      if socket.assigns.package_shown,
        do: Map.put(attrs, "package_source", SecretHosts.attrs(params)),
        else: attrs

    case Secrets.update_secret(scope, secret, attrs) do
      {:ok, secret} ->
        {:noreply, saved(socket, gettext("%{name} is saved.", name: secret.name))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket |> package_refused(params, changeset) |> assign(:form, secret_form(changeset))}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  # The value of a secret that a person names: a model provider's secret has no Add value.
  defp handle(
         "add_value",
         %{"secret_value" => params},
         %{assigns: %{act: :add_value}} = socket
       )
       when is_map(params) do
    %{current_scope: scope, secret: secret} = socket.assigns
    params = Map.take(params, ~w(value_id value first_value_id))

    case Secrets.add_value(scope, secret, params) do
      {:ok, _secret} ->
        {:noreply,
         saved(
           socket,
           gettext("%{value_id} is added to %{name}.",
             value_id: Value.normalise_value_id(params["value_id"]),
             name: socket.assigns.secret.name
           )
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: value_form(changeset), key_errors: %{})}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  defp handle(
         "set_value",
         %{"secret_value" => params},
         %{assigns: %{act: :change_value}} = socket
       )
       when is_map(params) do
    %{current_scope: scope, secret: secret, value: value, provider: provider} = socket.assigns
    params = ModelKeyDevice.put_login(params, socket)

    set =
      cond do
        # A provider's key with New value left empty: its settings alone, the value kept.
        provider && blank?(params["value"]) ->
          with_key_settings(params, socket.assigns.limit_windows, fn settings ->
            Connections.update_provider_key(scope, provider, value.value_id, %{
              "value_id" => value.value_id,
              "settings" => settings
            })
          end)

        provider ->
          with_key_settings(params, socket.assigns.limit_windows, fn settings ->
            Connections.set_provider_key(
              scope,
              provider,
              value.value_id,
              params["value"],
              settings
            )
          end)

        true ->
          Secrets.set_value(scope, secret, value.value_id, params["value"])
      end

    socket = if provider, do: assign(socket, :key_form, key_form(params)), else: socket

    case set do
      {:ok, _secret_or_provider} ->
        {:noreply,
         saved(
           socket,
           if(value.value_id,
             do:
               gettext("%{value} of %{name} is saved.",
                 value:
                   if(provider,
                     do: Identity.name_for_key(provider, value.id),
                     else: value.value_id
                   ),
                 name: secret.name
               ),
             else: gettext("The value of %{name} is saved.", name: secret.name)
           )
         )}

      {:settings, errors} ->
        value = value_changeset(Map.take(params, ["value"]), [])
        # An empty New value keeps the key's value: only the settings' errors show.
        value = if blank?(params["value"]), do: fresh(value), else: value
        {:noreply, assign(socket, form: value_form(value), key_errors: errors)}

      {:error, %Ecto.Changeset{data: %Setting{}} = changeset} ->
        {:noreply, assign(socket, :key_errors, ModelKeyComponents.errors(changeset))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: value_form(changeset), key_errors: %{})}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  defp handle(
         "rename_value",
         %{"secret_value" => params},
         %{assigns: %{act: :rename_value}} = socket
       )
       when is_map(params) do
    %{current_scope: scope, secret: secret, value: value} = socket.assigns

    case Secrets.rename_value(scope, secret, value.value_id, params["value_id"]) do
      {:ok, _secret_or_provider} ->
        {:noreply,
         saved(
           socket,
           gettext("%{value_id} of %{name} is now %{new}.",
             value_id: value.value_id,
             name: secret.name,
             new: Value.normalise_value_id(params["value_id"])
           )
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, value_form(changeset))}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  defp handle("delete_value", _params, %{assigns: %{act: :delete_value}} = socket) do
    %{current_scope: scope, secret: secret, value: value, provider: provider} = socket.assigns
    shown = value_name(socket.assigns.identities, value)

    deleted =
      if provider,
        do: Connections.delete_provider_key(scope, provider, value.value_id),
        else: Secrets.delete_value(scope, secret, value.value_id)

    case deleted do
      {:ok, _secret_or_provider} ->
        {:noreply,
         saved(
           socket,
           gettext("%{value} is deleted from %{name}.",
             value: shown,
             name: secret.name
           )
         )}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  # A model provider's keys go only with their provider: refused while it links them.
  defp handle("delete_secret", _params, %{assigns: %{act: :delete_secret}} = socket) do
    %{current_scope: scope, secret: secret} = socket.assigns

    case socket.assigns.provider && key_of(scope, secret.public_id) do
      {:ok, _secret, provider} ->
        {:noreply,
         held(
           socket,
           gettext(
             "Change or add a value instead. Model provider %{provider} uses this secret, so it cannot be deleted.",
             provider: provider.name
           )
         )}

      _plain_or_gone ->
        delete_secret(socket, scope, secret)
    end
  end

  defp handle("validate_variable", %{"variable" => params}, socket) when is_map(params) do
    changeset =
      %Variable{}
      |> Variables.change_variable(params)
      |> Map.put(:action, :validate)

    # Only what was typed in shows its error, as the reader goes (`used_input?/1`).
    {:noreply,
     assign(socket, form: to_form(changeset, as: "variable"), warning: warning(params["name"]))}
  end

  defp handle("create_variable", %{"variable" => params}, socket) when is_map(params) do
    scope = socket.assigns.current_scope

    # A target's variable has no lock.
    {holder, fields} =
      case socket.assigns.target do
        nil -> {:workspace, ~w(name value locked)}
        %Target{} = target -> {target, ~w(name value)}
      end

    case Variables.create_variable(scope, holder, Map.take(params, fields)) do
      {:ok, variable} ->
        {:noreply, saved(socket, gettext("%{name} is saved.", name: variable.name), :variables)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(socket, form: variable_form(changeset), warning: warning(params["name"]))}

      {:error, reason} ->
        {:noreply, refusal(socket, reason, :variables)}
    end
  end

  defp handle(
         "change_variable",
         %{"variable" => params},
         %{assigns: %{act: :change_variable}} = socket
       )
       when is_map(params) do
    %{current_scope: scope, variable: variable} = socket.assigns
    asked_at = DateTime.utc_now()

    case Variables.update_variable(scope, variable, %{"value" => params["value"]}) do
      {:ok, variable} ->
        {:noreply, saved(socket, value_saved(variable, asked_at), :variables)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, variable_form(changeset))}

      {:error, reason} ->
        {:noreply, refusal(socket, reason, :variables)}
    end
  end

  # The confirmation on a row acts on the variable its path named; the context asks again
  # whether the reader still may. A row's menu names its own variable (below).
  defp handle(event, params, %{assigns: %{act: act}} = socket)
       when {event, act} in [
              {"lock_variable", :lock_variable},
              {"unlock_variable", :unlock_variable},
              {"delete_variable", :delete_variable}
            ] and not is_map_key(params, "id"),
       do: {:noreply, change_variable(socket, event, socket.assigns.variable)}

  # Lock and Unlock act at once from the row's menu, which names the variable.
  defp handle(event, %{"id" => id}, socket)
       when event in ~w(lock_variable unlock_variable) do
    {:noreply, with_variable(socket, id, :edit, &change_variable(&1, event, &2))}
  end

  # A secret's lock or unlock from the confirmation its path opened, on its row.
  defp handle(event, params, %{assigns: %{act: act}} = socket)
       when {event, act} in [{"lock_secret", :lock_secret}, {"unlock_secret", :unlock_secret}] and
              not is_map_key(params, "id"),
       do: {:noreply, lock_secret(socket, event, socket.assigns.secret)}

  # From the row's menu, which names the secret.
  defp handle(event, %{"id" => id}, socket) when event in ~w(lock_secret unlock_secret) do
    {:noreply,
     with_secret(
       socket,
       id,
       nil,
       fn socket, secret, _value -> lock_secret(socket, event, secret) end,
       false
     )}
  end

  # A change without its page or its confirmation open: a second click of a button whose
  # confirmation has gone, or an event the page offers no control for. One who may change the view is shown the
  # list again; one who may not is refused, as a path the page offers no button for is.
  defp handle(event, _params, socket)
       when event in ~w(update_secret add_value set_value rename_value delete_value delete_secret
                        lock_secret unlock_secret) do
    if socket.assigns.may_write,
      do: {:noreply, reload(socket)},
      else: {:noreply, refused(socket, :"secret.write")}
  end

  defp handle(event, _params, socket)
       when event in ~w(change_variable lock_variable unlock_variable delete_variable) do
    if socket.assigns.may_edit,
      do: {:noreply, reload(socket)},
      else: {:noreply, refused(socket, :"variable.edit")}
  end

  # A refused save shows the hosts part again as the person left it, none of it a secret,
  # with the messages under their fields.
  defp package_refused(socket, params, changeset) do
    {hosts, errors} = SecretHosts.refused(params, changeset)
    assign(socket, package: hosts, package_errors: errors)
  end

  defp delete_secret(socket, scope, secret) do
    case Secrets.delete_secret(scope, secret) do
      {:ok, secret} ->
        {:noreply, saved(socket, gettext("%{name} is deleted.", name: secret.name))}

      {:error, reason} ->
        {:noreply, refusal(socket, reason)}
    end
  end

  # A secret's lock or unlock, said in the variables' words, with what it did to the targets
  # that set the name too. A refusal from the confirmation keeps it open.
  defp lock_secret(socket, event, secret) do
    %{current_scope: scope, targets: targets} = socket.assigns
    targets = Map.get(targets, String.downcase(secret.name), [])
    lock = event == "lock_secret"

    result =
      if lock,
        do: Secrets.lock_secret(scope, secret),
        else: Secrets.unlock_secret(scope, secret)

    case result do
      {:ok, secret} ->
        saved(
          socket,
          variable_done(
            if(lock, do: "lock_variable", else: "unlock_variable"),
            secret.name,
            targets
          )
        )

      {:error, reason} ->
        refusal(socket, reason)
    end
  end

  defp change_variable(socket, event, variable) do
    %{current_scope: scope, targets: targets} = socket.assigns
    targets = Map.get(targets, String.downcase(variable.name), [])

    result =
      case event do
        "lock_variable" -> Variables.lock_variable(scope, variable)
        "unlock_variable" -> Variables.unlock_variable(scope, variable)
        "delete_variable" -> Variables.delete_variable(scope, variable)
      end

    case result do
      {:ok, variable} ->
        saved(socket, variable_done(event, variable.name, targets), :variables)

      {:error, %Ecto.Changeset{} = changeset} ->
        not_done(socket, event, variable, changeset)

      {:error, reason} ->
        refusal(socket, reason, :variables)
    end
  end

  # A lock, an unlock or a deletion refused, on what it asks of the variable or on the
  # limits of the holders it reaches, which are checked where the change leaves them, so
  # a holder already over them refuses it too (a deletion that shrinks a holder already
  # over them, and grows none, is let through). The row's confirmation, when the change
  # came from it, stays open and says why; a lock or an unlock from the row's menu says
  # it in the flash. Either way the list is read again, and the row is as it was.
  defp not_done(socket, event, variable, changeset) do
    words = not_done_words(event, reasons(changeset))

    if confirming?(socket, event, variable),
      do: held(socket, words),
      else: back(socket, :error, words, :variables)
  end

  # The context's reason names no act, so the words say which did not happen.
  defp not_done_words("lock_variable", reason),
    do: gettext("Not locked: %{reason}", reason: reason)

  defp not_done_words("unlock_variable", reason),
    do: gettext("Not unlocked: %{reason}", reason: reason)

  defp not_done_words("delete_variable", reason),
    do: gettext("Not deleted: %{reason}", reason: reason)

  # Whether the change came from its confirmation, open on the variable's row.
  defp confirming?(socket, event, %Variable{id: id}) do
    %{act: act, variable: open} = socket.assigns

    match?(%Variable{id: ^id}, open) and
      {event, act} in [
        {"lock_variable", :lock_variable},
        {"unlock_variable", :unlock_variable},
        {"delete_variable", :delete_variable}
      ]
  end

  # What a change did, with what a lock or an unlock did to the targets that set the
  # variable too.
  defp variable_done("lock_variable", name, targets) do
    own = Enum.count(targets, &(&1.state == :own))

    if own > 0,
      do:
        ngettext(
          "%{name} is locked: %{number} target override is set aside.",
          "%{name} is locked: %{number} target overrides are set aside.",
          own,
          name: name,
          number: Format.number(own)
        ),
      else: gettext("%{name} is locked.", name: name)
  end

  defp variable_done("unlock_variable", name, targets) do
    ignored = Enum.count(targets, &(&1.state == :ignored))

    if ignored > 0,
      do:
        ngettext(
          "%{name} is unlocked: %{number} target override applies again.",
          "%{name} is unlocked: %{number} target overrides apply again.",
          ignored,
          name: name,
          number: Format.number(ignored)
        ),
      else: gettext("%{name} is unlocked.", name: name)
  end

  defp variable_done("delete_variable", name, _targets),
    do: gettext("%{name} is deleted.", name: name)

  # A value equal to the one the variable has is written nowhere and leaves no entry
  # (`Apiary.Variables.update_variable/3`): the variable comes back as it was, stamped
  # before this change was asked, and the flash says it has that value already.
  defp value_saved(%Variable{updated_at: updated_at, name: name}, asked_at) do
    if DateTime.before?(updated_at, asked_at),
      do: gettext("%{name} already has that value.", name: name),
      else: gettext("%{name} is changed.", name: name)
  end

  ## After a change, and its refusals

  defp blank?(%Login.Parsed{}), do: false
  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  # A provider's key as `Apiary.Connections` checks it, without the whitespace at its
  # ends, so the errors shown with the settings' are those of the save.
  defp value_changeset(%{"value" => %Login.Parsed{}} = params, opts) do
    # A sign-in is no text: its value has nothing to check, and no error of it shows.
    changeset = Value.changeset(%Value{}, Map.delete(params, "value"), opts)
    %{changeset | errors: Keyword.delete(changeset.errors, :value)}
  end

  defp value_changeset(params, opts), do: Value.changeset(%Value{}, trimmed(params), opts)

  defp trimmed(%{"value" => value} = params),
    do: %{params | "value" => Connections.trim_key(value)}

  defp trimmed(params), do: params

  # The write of a model provider's key with the settings its form sent, for a provider
  # with `limit_windows` (`ApiaryWeb.ModelKeyComponents.read_settings/2`); none is
  # written while they cannot be saved, and their errors come back as
  # `{:settings, errors}`.
  defp with_key_settings(params, limit_windows, fun) do
    case ModelKeyComponents.read_settings(params, limit_windows) do
      {:ok, settings} -> fun.(settings)
      {:error, errors} -> {:settings, errors}
    end
  end

  # Saved: the list read again, back on the view, the page and its field gone.
  defp saved(socket, words, view \\ :secrets) do
    socket
    |> put_flash(:info, words)
    |> reload()
    |> then(fn socket ->
      if socket.redirected,
        do: socket,
        else:
          push_patch(socket,
            to:
              list_path(
                socket.assigns.current_scope,
                view,
                socket.assigns.query,
                socket.assigns.target
              )
          )
    end)
  end

  defp refusal(socket, reason, view \\ :secrets)

  # A secret's deletion or a value's, refused while what it deletes stays: its
  # confirmation stays open and says why.
  defp refusal(socket, {:in_use, uses}, _view),
    do:
      held(
        socket,
        gettext("%{name} is used by %{uses}: unlink it there first.",
          name: socket.assigns.secret.name,
          uses: uses |> Enum.map(& &1.name) |> Enum.uniq() |> Enum.join(", ")
        )
      )

  defp refusal(socket, :last_value, _view), do: held(socket, last_value(socket.assigns.secret))

  defp refusal(socket, :too_many_values, view),
    do:
      back(
        socket,
        :error,
        gettext("A secret holds at most %{number} values.",
          number: Format.number(Secrets.max_values())
        ),
        view
      )

  defp refusal(socket, :key_unavailable, view) do
    words =
      if Apiary.Access.instance_admin?(socket.assigns.current_scope),
        do:
          gettext(
            "The values of this workspace cannot be read: the instance's encryption secret is not the one they were stored under."
          ),
        else:
          plain_text(
            rich_gettext(
              "%{contact_support}. The values of this workspace cannot be read: they were stored under another encryption secret.",
              contact_support: ApiaryWeb.Support.plain()
            )
          )

    back(socket, :error, words, view)
  end

  defp refusal(socket, :not_found, view) do
    socket = reload_scope(socket)

    if socket.redirected,
      do: socket,
      else:
        back(
          socket,
          :error,
          if(view == :variables,
            do: gettext("That variable is no longer in this workspace."),
            else: gettext("That secret is no longer in this workspace.")
          ),
          view
        )
  end

  defp refusal(socket, :forbidden, view), do: unauthorized(socket, write_action(view))

  # Any other refusal: a deletion's changeset (a form's is answered under its fields), or
  # a reason no clause above names. A deletion's confirmation stays open and says why; a
  # form's page goes back to the view and says it in the flash.
  defp refusal(socket, reason, view) do
    deleting? = socket.assigns.act in [:delete_secret, :delete_value]

    words =
      case reason do
        %Ecto.Changeset{} = changeset when deleting? ->
          gettext("Not deleted: %{reason}", reason: reasons(changeset))

        _other when deleting? ->
          gettext("Not deleted.")

        _other ->
          gettext("Not saved.")
      end

    if deleting?, do: held(socket, words), else: back(socket, :error, words, view)
  end

  defp reasons(changeset),
    do: Enum.map_join(changeset.errors, " ", fn {_field, error} -> translate_error(error) end)

  defp last_value(secret),
    do:
      gettext(
        "%{name} has one value, which goes only with the secret: delete the secret instead.",
        name: secret.name
      )

  defp value_gone(secret),
    do: gettext("That value is no longer in %{name}.", name: secret.name)

  # A change its confirmation asked for, refused while what it acts on stays: the list read
  # again, and the confirmation still open, saying why under its question
  # (`refusal_line/1`). Nothing mounts again, so the focus stays on the button that acted.
  defp held(socket, words), do: socket |> reload() |> assign(:refusal, words)

  # Back to the view, with a word, the list read again.
  defp back(socket, kind, words, view \\ nil) do
    view = view || socket.assigns.view

    socket
    |> put_flash(kind, words)
    |> reload()
    |> then(fn socket ->
      if socket.redirected,
        do: socket,
        else:
          push_patch(socket,
            to:
              list_path(
                socket.assigns.current_scope,
                view,
                socket.assigns.query,
                socket.assigns.target
              )
          )
    end)
  end

  # A path or an event for a change the reader may not make, `action`, which the page
  # offers no control for.
  defp refused(socket, action),
    do: back(socket, :error, only_admins_change(socket.assigns.current_scope, action))

  # Who may change a view, `action`, in the edition's words where it has some.
  defp only_admins_change(scope, action),
    do: ApiaryWeb.Access.who_may(scope, action, gettext("Only owners and admins change this."))

  # The action that changes a view.
  defp write_action(:variables), do: :"variable.edit"
  defp write_action(_secrets), do: :"secret.write"

  # Refused on the membership as it is now: the page's scope is stale, and is read again,
  # with what the reader may. A membership that is gone sends the page to `/`; a reader
  # whom the edition lets read the organisation is told so, and anyone else who may take
  # `action`.
  defp unauthorized(socket, action) do
    socket = reload_scope(socket)

    cond do
      socket.redirected ->
        socket

      Access.reader(socket.assigns.current_scope) ->
        socket
        |> mays()
        |> back(:error, ApiaryWeb.Access.reads_only(socket.assigns.current_scope))

      true ->
        socket |> mays() |> refused(action)
    end
  end

  # The scope read again (`ApiaryWeb.UserAuth.reload_scope/1`). A membership that is gone
  # sends the page to `/`, and says why when the reload did not.
  defp reload_scope(socket) do
    socket = UserAuth.reload_scope(socket)

    if socket.redirected && !Phoenix.Flash.get(socket.assigns.flash, :error),
      do: put_flash(socket, :error, gettext("You are no longer a member of this workspace.")),
      else: socket
  end

  ## Forms

  # A form of a secret or a value: the changeset the context handed back holds no value
  # (`Apiary.Secrets.change_secret/2`), and the field is marked as used, so an error on
  # the value shows under it, without the value.
  defp secret_form(changeset), do: changeset |> used_value() |> to_form(as: "secret")

  defp value_form(changeset),
    do: changeset |> as_value() |> used_value() |> to_form(as: "secret_value")

  # A refusal of a model provider's keys comes on the provider's changeset
  # (`Apiary.Connections`): its errors go on a value's, under the same fields.
  defp as_value(%Ecto.Changeset{data: %Connection{}} = changeset),
    do: %{Ecto.Changeset.change(%Value{}) | errors: changeset.errors, valid?: false}

  defp as_value(changeset), do: changeset

  defp used_value(%Ecto.Changeset{} = changeset) do
    changeset = used(changeset)
    params = Map.put(changeset.params, "value", "")
    %{changeset | params: params, changes: Map.delete(changeset.changes, :value)}
  end

  defp variable_form(%Ecto.Changeset{} = changeset), do: to_form(used(changeset), as: "variable")

  # A form as its page opens: nothing is typed yet, so nothing is wrong yet.
  defp fresh(%Ecto.Changeset{} = changeset), do: %{changeset | errors: [], valid?: true}

  # A field with an error is a used one, so the error shows under it, however the
  # changeset came to have it: a context's check adds an error to a changeset that may
  # have no params for the field, nor an action.
  defp used(%Ecto.Changeset{errors: []} = changeset),
    do: %{changeset | params: changeset.params || %{}}

  defp used(%Ecto.Changeset{} = changeset) do
    params =
      Enum.reduce(changeset.errors, changeset.params || %{}, fn {field, _error}, params ->
        Map.put_new(params, to_string(field), "")
      end)

    %{changeset | params: params, action: changeset.action || :validate}
  end
end

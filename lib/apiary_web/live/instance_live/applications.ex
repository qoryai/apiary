defmodule ApiaryWeb.InstanceLive.Applications do
  @moduledoc """
  Instance settings › Applications, `/instance/applications`: the applications that people
  open with their account here (`Apiary.ConnectedApplications`), for the instance's admins;
  anyone else gets the page for a path that does not exist.

  The page lists each application's name, which opens it, and its address. Add application
  (`…/new`) and an application (`…/:application_id`) are the same form: the name, the two
  addresses and the public key, a JWK. A refusal is under its field. An application's page
  has the danger zone too, with Remove application…, confirmed in place (`…/remove`). Each
  save and removal needs a recent sign-in, and leads back to the list. The form asks for it
  before it opens, and opens after the log-in (`ApiaryWeb.RecentSignIn`). Where the sign-in
  passes the limit of a save while the form is open, the save leads to the log-in page too,
  then to the form as it was before anything was typed.

  A private key sent by mistake is refused, and taken out of the form.
  """
  use ApiaryWeb, :live_view

  on_mount {ApiaryWeb.Access, :instance}

  alias Apiary.{Access, ConnectedApplications}
  alias Apiary.ConnectedApplications.Application
  alias ApiaryWeb.{Format, RecentSignIn, SettingsComponents}

  @index "/instance/applications"
  @fields ~w(name address return_address public_key)

  @impl true
  def mount(_params, _session, socket) do
    instance = socket.assigns.scope

    if Access.can?(instance, :"connected_application.create", instance.organisation),
      do: {:ok, socket |> assign(application: nil, form: nil) |> load()},
      else: raise(ApiaryWeb.NotFound)
  end

  # The list, and the links at the foot of the sidebar.
  defp load(socket) do
    %{user: user, organisation: organisation} = socket.assigns.current_scope
    links = ConnectedApplications.list_for(user, organisation)

    socket
    |> assign(applications: ConnectedApplications.list())
    |> update(:nav_counts, &(&1 && Map.put(&1, :applications, links)))
  end

  @impl true
  def handle_params(params, uri, socket) do
    %{live_action: action, form: form, current_scope: scope} = socket.assigns
    socket = assign(socket, :path, URI.parse(uri).path)

    # Only as the form opens: one that is open keeps what is typed when the removal opens.
    if action == :index or form != nil or RecentSignIn.recent?(scope),
      do: {:noreply, socket |> apply_action(action, params) |> put_title()},
      else: {:noreply, sign_in_again(socket)}
  end

  defp apply_action(socket, :index, _params), do: assign(socket, application: nil, form: nil)

  defp apply_action(socket, :new, _params),
    do: assign(socket, application: nil, form: to_form(%{}, as: :application))

  # An application's page, its removal open or not: the form keeps what is typed when the
  # removal opens and closes.
  defp apply_action(socket, _show, %{"application_id" => id}) do
    case {ConnectedApplications.get(id), socket.assigns.application} do
      {nil, _shown} ->
        push_patch(socket, to: @index)

      {%Application{}, %Application{id: ^id}} ->
        socket

      {%Application{} = application, _another} ->
        assign(socket,
          application: application,
          form: to_form(values(application), as: :application)
        )
    end
  end

  defp values(%Application{} = application) do
    %{
      "name" => application.name,
      "address" => application.address,
      "return_address" => application.return_address,
      "public_key" =>
        ~w(kty crv x y)
        |> Enum.map(&{&1, application.public_key[&1]})
        |> Jason.OrderedObject.new()
        |> Jason.encode!(pretty: true)
    }
  end

  defp put_title(socket) do
    %{live_action: action, application: application} = socket.assigns
    section = gettext("Applications")
    words = if action == :index, do: [section], else: [title(action, application), section]

    assign(socket,
      page_title: SettingsComponents.page_title(socket.assigns.current_scope, :instance, words)
    )
  end

  defp title(:new, _application), do: gettext("Add application")
  defp title(_show, %Application{name: name}), do: name
  # On the way back to the list.
  defp title(_show, nil), do: gettext("Applications")

  @impl true
  def handle_event("validate", %{"application" => params}, socket),
    do: {:noreply, assign(socket, form: to_form(params, as: :application))}

  def handle_event("save", %{"application" => params}, socket) do
    %{current_scope: scope, application: application} = socket.assigns
    attrs = Map.take(params, @fields)

    result =
      if application,
        do: ConnectedApplications.update(scope, application, attrs),
        else: ConnectedApplications.create(scope, attrs)

    case result do
      {:ok, saved} ->
        message =
          if application,
            do: gettext("%{name} saved.", name: saved.name),
            else: gettext("%{name} added.", name: saved.name)

        {:noreply, back(socket, message)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: refused_form(changeset, params))}

      {:error, reason} ->
        {:noreply, refused(socket, reason)}
    end
  end

  def handle_event("remove", _params, socket) do
    case ConnectedApplications.delete(socket.assigns.current_scope, socket.assigns.application) do
      {:ok, removed} ->
        {:noreply, back(socket, gettext("%{name} is removed.", name: removed.name))}

      {:error, reason} ->
        {:noreply, refused(socket, reason)}
    end
  end

  defp back(socket, message),
    do: socket |> load() |> put_flash(:info, message) |> push_patch(to: @index)

  defp refused(socket, :sudo), do: sign_in_again(socket)

  # Removed since, or no longer an instance admin.
  defp refused(socket, _reason), do: socket |> load() |> push_patch(to: @index)

  # The page's path again, as a request, which leads to the log-in page and back here
  # (`ApiaryWeb.RecentSignIn`).
  defp sign_in_again(socket), do: redirect(socket, to: socket.assigns.path)

  # The form with one line under each refused field.
  defp refused_form(changeset, params) do
    errors =
      for {field, [{_message, opts} | _more]} <-
            Enum.group_by(changeset.errors, &elem(&1, 0), &elem(&1, 1)),
          do: {field, {line(field, opts[:validation] || opts[:constraint], changeset), []}}

    params =
      if match?({_message, [validation: :private_key]}, changeset.errors[:public_key]),
        do: Map.put(params, "public_key", ""),
        else: params

    to_form(params, as: :application, errors: errors)
  end

  defp line(:name, _reason, _changeset),
    do: gettext("Write a name of 1 to 100 characters on one line, with no tabs.")

  defp line(:address, :unique, changeset),
    do:
      gettext("Choose another address: %{address} exists.",
        address: Ecto.Changeset.get_field(changeset, :address)
      )

  defp line(:public_key, :private_key, _changeset),
    do: gettext("This is the private key. Paste the public key.")

  defp line(:public_key, _reason, _changeset), do: gettext("Paste a P-256 public key as a JWK.")

  defp line(_address, :length, _changeset),
    do:
      gettext("Write at most %{number} characters.",
        number: Format.number(Application.max_address())
      )

  defp line(_address, _reason, _changeset),
    do:
      gettext(
        "Correct the address: write it as https://, a host, an optional port and an optional path."
      )

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      place={:instance}
      section={:applications}
    >
      <.settings_page section={:applications} title={gettext("Applications")} measure="list">
        <:subtitle>
          {gettext("Applications people sign in to with their Qory account.")}
        </:subtitle>
        <:actions>
          <.button id="application-add" variant="primary" patch="/instance/applications/new">
            {gettext("Add application")}
          </.button>
        </:actions>

        <.table
          :if={@applications != []}
          id="applications"
          label={gettext("Applications")}
          rows={@applications}
          row_id={&"application-#{&1.id}"}
        >
          <:col :let={application} label={gettext("Name")} kind="title">
            <.link
              patch={"/instance/applications/#{application.id}"}
              class="font-medium hover:underline"
            >
              {application.name}
            </.link>
          </:col>
          <:col :let={application} label={gettext("Address")}>
            <span class="q-mono text-[12.5px]">{application.address}</span>
          </:col>
        </.table>

        <.empty_state
          :if={@applications == []}
          icon={nil}
          tone="neutral"
          title={gettext("No application yet")}
        />
      </.settings_page>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      place={:instance}
      section={:applications}
    >
      <:crumb>{title(@live_action, @application)}</:crumb>
      <.settings_page section={:applications} title={title(@live_action, @application)}>
        <.form
          :if={@form}
          for={@form}
          id="application-form"
          phx-change="validate"
          phx-submit="save"
          class="q-form"
          novalidate
        >
          <.input field={@form[:name]} type="text" label={gettext("Name")} autocomplete="off" />
          <.input
            field={@form[:address]}
            type="text"
            label={gettext("Address")}
            placeholder="https://reports.example.com"
            autocomplete="off"
          />
          <.input
            field={@form[:return_address]}
            type="text"
            label={gettext("Return address after sign-in")}
            placeholder="https://reports.example.com/signed-in"
            autocomplete="off"
          />
          <.input
            field={@form[:public_key]}
            type="textarea"
            rows="6"
            label={gettext("Public key")}
            placeholder={~s({"kty": "…", …})}
            class="font-mono"
            spellcheck="false"
          />
          <SettingsComponents.save id="application-save" cancel="/instance/applications">
            <.button type="submit" variant="primary" loading_text={gettext("Saving")}>
              {if @live_action == :new, do: gettext("Add"), else: gettext("Save")}
            </.button>
          </SettingsComponents.save>
        </.form>

        <SettingsComponents.danger_zone :if={@application} id="application-danger">
          <SettingsComponents.danger_action
            id="application-remove"
            title={gettext("Remove this application")}
            button={gettext("Remove application…")}
            open={@live_action == :remove}
            open_path={"/instance/applications/#{@application.id}/remove"}
            close_path={"/instance/applications/#{@application.id}"}
            question={gettext("Remove %{name}?", name: @application.name)}
            submit="remove"
            confirm_label={gettext("Yes, remove")}
            busy_label={gettext("Removing")}
          >
            {gettext("People can no longer sign in to it with their Qory account.")}
          </SettingsComponents.danger_action>
        </SettingsComponents.danger_zone>
      </.settings_page>
    </Layouts.app>
    """
  end
end

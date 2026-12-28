defmodule ApiaryWeb.UserLive.MemberKeysPart do
  @moduledoc """
  Keys for qory, a part of a person's Account page (`ApiaryWeb.UserLive.Settings`): their
  member keys (`Apiary.AccessKeys.create_member_code/2`), on an instance with the feature
  `secrets`. A key is made on the computer that uses it, with a command that carries a
  one-time code: Get the command makes a code at once and opens
  `/users/settings/member-keys/new-code`, where the part shows the command, waits for the
  key the code brings, and says the key is active once it arrives. The part lists the
  person's keys in use, newest first: each key's name, when it was made and when it was
  last used, with Revoke…, confirmed in place at
  `/users/settings/member-keys/:key_id/revoke`.

  **The page holds the code in its process only**, as Instance settings › Diagnostics keys
  does (`ApiaryWeb.InstanceLive.DiagnosticsKeys`): wrapped in a function, so no inspection
  of the process's state prints it, and held until the reader leaves the command's path.
  No path, flash or title carries it, and nothing logs it.

  The Account page calls `mount/1`, `params/2`, `event/3` and `info/2`, and renders
  `part/1`. Its assigns are named `member_*`.
  """
  use ApiaryWeb, :html

  import Phoenix.LiveView, only: [connected?: 1, push_patch: 2, put_flash: 3, redirect: 2]

  alias Apiary.AccessKeys
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Contract.Enrolment
  alias Apiary.Nodes.Node
  alias ApiaryWeb.{NodeComponents, SettingsComponents}

  @doc "mount/1 assigns the part's state: the person's keys, and no code."
  def mount(socket) do
    socket
    |> assign(
      # With the log-in from the terminal, `ApiaryWeb.UserLive.ComputersPart` takes its place.
      member_keys?: Apiary.Features.on?(:secrets) and not Apiary.Features.on?(:member_sessions),
      member_issued: nil,
      member_carry: false,
      member_key: nil,
      member_subscribed: nil
    )
    |> load()
  end

  @doc """
  params/2 follows the page's path: the command's code is kept only on the patch from Get
  the command to its path, and a revoke's path names a key of the list.
  """
  def params(socket, params) do
    action = socket.assigns.live_action

    issued =
      if socket.assigns.member_carry and action == :member_code,
        do: socket.assigns.member_issued

    socket
    |> assign(member_issued: issued, member_carry: false, member_key: nil)
    |> apply_action(action, params)
  end

  defp apply_action(%{assigns: %{member_keys?: false}} = socket, action, _params)
       when action in [:member_code, :member_key_revoke],
       do: push_patch(socket, to: ~p"/users/settings")

  defp apply_action(%{assigns: %{member_issued: %{}}} = socket, :member_code, _params),
    do: socket

  defp apply_action(socket, :member_code, _params),
    do: push_patch(socket, to: ~p"/users/settings")

  defp apply_action(socket, :member_key_revoke, %{"key_id" => key_id}) do
    case Enum.find(socket.assigns.member_keys, &(&1.key_id == key_id)) do
      %AccessKey{} = key -> assign(socket, :member_key, key)
      nil -> push_patch(socket, to: ~p"/users/settings")
    end
  end

  defp apply_action(socket, _action, _params), do: socket

  @doc "event/3 handles the part's events, each named `member_*`."
  def event("member_code", _params, %{assigns: %{member_keys?: true}} = socket) do
    if socket.assigns.member_full do
      {:noreply, load(socket)}
    else
      case AccessKeys.create_member_code(socket.assigns.current_scope) do
        {:ok, row, code} ->
          # The code as the computer sends it, in a function: shown by the command's path
          # once, and printed by nothing else.
          code = Enrolment.issued_code(code, Apiary.SigningKey.fingerprint())

          {:noreply,
           socket
           |> assign(
             member_issued: %{row: row, code: fn -> code end, arrived: nil},
             member_carry: true
           )
           |> load()
           |> push_patch(to: ~p"/users/settings/member-keys/new-code")}

        {:error, :sudo} ->
          {:noreply,
           socket
           |> put_flash(:error, gettext("You must re-authenticate to access this page."))
           |> redirect(to: ~p"/users/log-in")}

        {:error, _not_saved} ->
          {:noreply, to_index(socket, :error, gettext("Nothing was changed. Try again."))}
      end
    end
  end

  def event(
        "member_revoke",
        _params,
        %{assigns: %{live_action: :member_key_revoke, member_key: %AccessKey{} = key}} = socket
      ) do
    case AccessKeys.revoke_member_key(socket.assigns.current_scope, key) do
      {:ok, key} ->
        {:noreply, to_index(socket, :info, gettext("%{label} is revoked.", label: key.label))}

      # The key is gone: the list as it is now.
      {:error, :not_found} ->
        {:noreply, socket |> load() |> push_patch(to: ~p"/users/settings")}

      {:error, _not_saved} ->
        {:noreply, to_index(socket, :error, gettext("Nothing was changed. Try again."))}
    end
  end

  def event(_event, _params, socket), do: {:noreply, load(socket)}

  @doc "info/2 lists a key that arrived on the person's member node."
  def info({:key_enrolled, %{node_id: id}}, %{assigns: %{member_subscribed: id}} = socket),
    do: {:noreply, load(socket)}

  def info(_message, socket), do: {:noreply, socket}

  # The person's keys, and their member node's topic, once the node is there: a key that
  # arrives is listed at once.
  defp load(%{assigns: %{member_keys?: false}} = socket),
    do: assign(socket, member_keys: [], member_full: false)

  defp load(socket) do
    keys = AccessKeys.list_member_keys(socket.assigns.current_scope)

    socket
    |> assign(member_keys: keys, member_full: length(keys) >= AccessKeys.member_key_limit())
    |> subscribe()
    |> note_arrival()
  end

  defp subscribe(%{assigns: %{member_subscribed: nil}} = socket) do
    with true <- connected?(socket),
         %Node{} = node <- AccessKeys.member_node(socket.assigns.current_scope),
         :ok <-
           Phoenix.PubSub.subscribe(
             Apiary.PubSub,
             AccessKeys.topic(AccessKeys.place_id(node), node.id)
           ) do
      assign(socket, :member_subscribed, node.id)
    else
      _not_yet -> socket
    end
  end

  defp subscribe(socket), do: socket

  # The command's code, once the key it brings is listed: the part says the key is active,
  # and lets go of the code, which is spent.
  defp note_arrival(
         %{assigns: %{member_issued: %{arrived: nil, row: %{id: code_id}} = issued}} = socket
       ) do
    case Enum.find(socket.assigns.member_keys, &(&1.enrolment_code_id == code_id)) do
      nil -> socket
      key -> assign(socket, :member_issued, %{issued | arrived: key, code: nil})
    end
  end

  defp note_arrival(socket), do: socket

  defp to_index(socket, kind, words) do
    socket
    |> put_flash(kind, words)
    |> load()
    |> push_patch(to: ~p"/users/settings")
  end

  defp command(code),
    do: "qory apiary enrol " <> NodeComponents.shell_word(ApiaryWeb.Endpoint.url()) <> " " <> code

  defp asked?(%AccessKey{id: id}, %AccessKey{id: id}), do: true
  defp asked?(_asked, _key), do: false

  @doc "part/1 is the part: the person's keys, and the command for a new one."
  attr :keys, :list, required: true
  attr :full, :boolean, required: true
  attr :issued, :map, default: nil
  attr :asked, :any, default: nil

  def part(assigns) do
    ~H"""
    <SettingsComponents.part id="member-keys" title={gettext("Keys for qory")} count={length(@keys)}>
      <ul :if={@keys != []} id="member-keys-list" class="grid gap-3">
        <li
          :for={key <- @keys}
          id={"member-key-#{key.key_id}"}
          class="grid gap-2 rounded-box border border-line bg-base-100 p-4 text-[13px]/5"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <span id={"member-key-#{key.key_id}-label"} class="font-medium">{key.label}</span>
            <.button
              :if={!asked?(@asked, key)}
              id={"member-key-#{key.key_id}-revoke"}
              size="xs"
              patch={~p"/users/settings/member-keys/#{key.key_id}/revoke"}
            >
              {gettext("Revoke…")}
            </.button>
          </div>
          <dl class="grid grid-cols-[max-content_minmax(0,1fr)] gap-x-6 gap-y-1">
            <dt class="text-faint">{gettext("Made")}</dt>
            <dd id={"member-key-#{key.key_id}-made"}>{Format.time(key.received_at)}</dd>
            <dt class="text-faint">{gettext("Last used")}</dt>
            <dd id={"member-key-#{key.key_id}-used"}>
              {if key.last_used_at, do: Format.time(key.last_used_at), else: gettext("Never")}
            </dd>
          </dl>
          <.inline_confirm
            :if={asked?(@asked, key)}
            id={"member-key-#{key.key_id}-confirm"}
            question={gettext("Revoke %{label}?", label: key.label)}
            cancel={~p"/users/settings"}
          >
            {gettext(
              "It is revoked at once, and its public key can never be used again. This cannot be undone."
            )}
            <:action>
              <.button
                id={"member-key-#{key.key_id}-confirm-button"}
                variant="danger"
                size="xs"
                phx-click="member_revoke"
                loading_text={gettext("Revoking")}
              >
                {gettext("Yes, revoke")}
              </.button>
            </:action>
          </.inline_confirm>
        </li>
      </ul>

      <div :if={@issued} id="member-code-issued" class="grid gap-4" aria-live="polite">
        <%= if @issued.arrived do %>
          <div id="member-code-arrived">
            <.notice kind={:success}>
              <strong>{gettext("%{label} is active.", label: @issued.arrived.label)}</strong>
              {gettext("It arrived at %{time}.", time: Format.time(@issued.arrived.received_at))}
            </.notice>
          </div>
        <% else %>
          <div class="grid gap-1.5">
            <p id="member-code-run" class="text-[13px]/5">
              {gettext("On the computer where you use qory, run:")}
            </p>
            <div tabindex="-1" phx-mounted={JS.focus(to: "#member-code-command")}>
              <.code_block
                id="member-code-command"
                code={command(@issued.code.())}
                copy_label={gettext("Copy command")}
                wrap
              />
            </div>
          </div>
          <.listening id="member-code-waiting">
            {gettext("Waiting for the command to run. This page shows when the key arrives.")}
          </.listening>
          <p id="member-code-works" class="text-[13px]/5 text-muted">
            {gettext(
              "It works once, until %{time}, %{minutes} minutes from when you got it. This is the only time it is shown.",
              time: Format.time(@issued.row.expires_at),
              minutes: Format.number(AccessKeys.code_ttl_minutes())
            )}
          </p>
        <% end %>
        <div>
          <.button id="member-code-done" patch={~p"/users/settings"}>
            {gettext("Done")}
          </.button>
        </div>
      </div>

      <p :if={!@issued and @full} id="member-keys-full" class="text-[13px]/5 text-muted">
        {gettext("You have %{count} keys, the most allowed. Revoke one to add another.",
          count: AccessKeys.member_key_limit()
        )}
      </p>
      <div :if={!@issued and !@full}>
        <.button id="member-code-button" phx-click="member_code">
          {gettext("Get the command")}
        </.button>
      </div>
    </SettingsComponents.part>
    """
  end
end

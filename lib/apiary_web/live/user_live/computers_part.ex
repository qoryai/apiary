defmodule ApiaryWeb.UserLive.ComputersPart do
  @moduledoc false
  # Computers, a part of a person's Account page (`ApiaryWeb.UserLive.Settings`), with the
  # feature `member_sessions`, in place of Keys for qory (`ApiaryWeb.UserLive.MemberKeysPart`):
  # the computers they logged in from in the terminal, each a member key of that log-in
  # (`Apiary.AccessKeys.create_login_code/3`), newest first, with when the person logged in
  # there and when the key was last used. Log out… revokes the key, confirmed in place at
  # `/users/settings/computers/:key_id/log-out`. Under them, the command that logs in from
  # another computer.
  #
  # The Account page calls `mount/1`, `params/2`, `event/3` and `info/2`, and renders
  # `part/1`. Its assigns are named `computer*`.
  use ApiaryWeb, :html

  import Phoenix.LiveView, only: [connected?: 1, push_patch: 2, put_flash: 3]

  alias Apiary.AccessKeys
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Nodes.Node
  alias ApiaryWeb.{NodeComponents, SettingsComponents}

  # mount/1 assigns the part's state. A computer that logs in is listed at once, on the
  # topic of the person's member node, once they have one.
  def mount(socket) do
    socket = assign(socket, computers?: Apiary.Features.on?(:member_sessions), computer: nil)

    with true <- socket.assigns.computers? and connected?(socket),
         %Node{} = node <- AccessKeys.member_node(socket.assigns.current_scope) do
      topic = AccessKeys.topic(AccessKeys.place_id(node), node.id)
      :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, topic)
    end

    load(socket)
  end

  # params/2 follows the page's path: a log-out's names a computer of the list.
  def params(%{assigns: %{live_action: :computer_log_out}} = socket, %{"key_id" => key_id}) do
    case Enum.find(socket.assigns.computers, &(&1.key_id == key_id)) do
      %AccessKey{} = computer -> assign(socket, :computer, computer)
      nil -> push_patch(socket, to: ~p"/users/settings")
    end
  end

  def params(socket, _params), do: assign(socket, :computer, nil)

  def event("computer_log_out", _params, %{assigns: %{computer: %AccessKey{} = key}} = socket) do
    case AccessKeys.revoke_member_key(socket.assigns.current_scope, key) do
      {:ok, key} ->
        {:noreply,
         to_index(socket, :info, gettext("%{computer} is logged out.", computer: key.label))}

      # Logged out meanwhile: the list as it is now.
      {:error, :not_found} ->
        {:noreply, socket |> load() |> push_patch(to: ~p"/users/settings")}

      {:error, _not_saved} ->
        {:noreply, to_index(socket, :error, gettext("Nothing was changed. Try again."))}
    end
  end

  def event(_event, _params, socket), do: {:noreply, load(socket)}

  def info({:key_enrolled, _key}, %{assigns: %{computers?: true}} = socket), do: load(socket)
  def info(_message, socket), do: socket

  defp load(%{assigns: %{computers?: true}} = socket),
    do: assign(socket, :computers, AccessKeys.list_member_keys(socket.assigns.current_scope))

  defp load(socket), do: assign(socket, :computers, [])

  defp to_index(socket, kind, words) do
    socket
    |> put_flash(kind, words)
    |> load()
    |> push_patch(to: ~p"/users/settings")
  end

  defp command,
    do: "qory apiary login " <> NodeComponents.shell_word(ApiaryWeb.Endpoint.url())

  defp asked?(%AccessKey{id: id}, %AccessKey{id: id}), do: true
  defp asked?(_asked, _computer), do: false

  attr :computers, :list, required: true
  attr :asked, :any, default: nil

  def part(assigns) do
    ~H"""
    <SettingsComponents.part id="computers" title={gettext("Computers")} count={length(@computers)}>
      <ul :if={@computers != []} id="computers-list" class="grid gap-3">
        <li
          :for={computer <- @computers}
          id={"computer-#{computer.key_id}"}
          class="grid gap-2 rounded-box border border-line bg-base-100 p-4 text-[13px]/5"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <span id={"computer-#{computer.key_id}-name"} class="font-medium">{computer.label}</span>
            <.button
              :if={!asked?(@asked, computer)}
              id={"computer-#{computer.key_id}-log-out"}
              size="xs"
              patch={~p"/users/settings/computers/#{computer.key_id}/log-out"}
            >
              {gettext("Log out…")}
            </.button>
          </div>
          <dl class="grid grid-cols-[max-content_minmax(0,1fr)] gap-x-6 gap-y-1">
            <dt class="text-faint">{gettext("Signed in")}</dt>
            <dd id={"computer-#{computer.key_id}-signed-in"}>{Format.time(computer.received_at)}</dd>
            <dt class="text-faint">{gettext("Last used")}</dt>
            <dd id={"computer-#{computer.key_id}-used"}>
              {if computer.last_used_at,
                do: Format.time(computer.last_used_at),
                else: gettext("Never")}
            </dd>
          </dl>
          <.inline_confirm
            :if={asked?(@asked, computer)}
            id={"computer-#{computer.key_id}-confirm"}
            question={gettext("Log out %{computer}?", computer: computer.label)}
            cancel={~p"/users/settings"}
          >
            {gettext("It can do nothing as you until you log in there again.")}
            <:action>
              <.button
                id={"computer-#{computer.key_id}-confirm-button"}
                variant="danger"
                size="xs"
                phx-click="computer_log_out"
              >
                {gettext("Yes, log out")}
              </.button>
            </:action>
          </.inline_confirm>
        </li>
      </ul>

      <.code_block
        id="computers-command"
        code={command()}
        copy_label={gettext("Copy command")}
        wrap
      />
    </SettingsComponents.part>
    """
  end
end

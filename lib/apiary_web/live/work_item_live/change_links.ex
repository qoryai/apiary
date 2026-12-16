defmodule ApiaryWeb.WorkItemLive.ChangeLinks do
  # A member's acts on the links of the work item page's Change requests row
  # (`ApiaryWeb.WorkItemLive.Show`, `ApiaryWeb.ChangeRequestComponents`): Link a change
  # request's form, and Remove link's confirmation. Show calls it; it writes through
  # `Apiary.ChangeRequests.Links` alone. What this module keeps:
  #
  #   * `:change_link` - what is open: `:link` and `%{value:, error:}`, the form, with the
  #     address given and the words of its error; `:remove` and the public id of a change
  #     request, the confirmation; or nil;
  #   * `:change_unlinked` - the change request whose link this page removed last, `%{id:,
  #     ref:}`, for the note under the list; nil for none;
  #   * `:change_focus` - where the focus goes, `{count, suffix}`, the end of an element's id
  #     in the row (`ChangeRequestComponents.change_requests/1`); the count makes each move
  #     a new one.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Phoenix.Component, only: [assign: 2, update: 3]

  alias Apiary.ChangeRequests.Links
  alias ApiaryWeb.SourceComponents
  alias Phoenix.LiveView.Socket

  @typedoc "What is open in the row."
  @type open ::
          {:link, %{value: String.t(), error: String.t() | nil}} | {:remove, String.t()} | nil

  @events [
    "link_change",
    "link_change_address",
    "link_change_draft",
    "cancel_link_change",
    "remove_link",
    "confirm_remove_link",
    "cancel_remove_link"
  ]

  @doc false
  # events/0 is the events this module handles for Show.
  @spec events() :: [String.t()]
  def events, do: @events

  @doc false
  # mount/1 puts what this module keeps, as a page shows it first.
  @spec mount(Socket.t()) :: Socket.t()
  def mount(socket),
    do: assign(socket, change_link: nil, change_unlinked: nil, change_focus: {0, nil})

  @doc false
  # still_open/3 is the socket once the page read `groups`, the work item's change
  # requests, again: nothing is open for a reader who may not act (`may_act?`), and the
  # confirmation of a link that is gone closes, with the focus on Link a change request.
  @spec still_open(Socket.t(), [map], boolean) :: Socket.t()
  def still_open(socket, _groups, false = _may_act?), do: assign(socket, change_link: nil)

  def still_open(%{assigns: %{change_link: {:remove, id}}} = socket, groups, true) do
    if removable(groups, id),
      do: socket,
      else: socket |> assign(change_link: nil) |> focus("link")
  end

  def still_open(socket, _groups, true), do: socket

  @doc false
  # handle_event/3 is the socket after one of `events/0`, with `:ok`, with `:open` where it
  # opened the form or the confirmation, or with `:read` where Show reads the page again:
  # after an act, and after one that was refused.
  @spec handle_event(String.t(), map, Socket.t()) :: {:ok | :open | :read, Socket.t()}
  def handle_event(event, params, %{assigns: %{can: %{link_change: true}}} = socket),
    do: handle(event, params, socket)

  def handle_event(_event, _params, socket), do: {:ok, socket}

  defp handle("link_change", _params, socket),
    do: {:open, assign(socket, change_link: {:link, %{value: "", error: nil}})}

  defp handle("cancel_link_change", _params, socket),
    do: {:ok, socket |> assign(change_link: nil) |> focus("link")}

  # The address as it is typed, so a page drawn again keeps it.
  defp handle("link_change_draft", %{"address" => address}, socket) when is_binary(address) do
    case socket.assigns.change_link do
      {:link, form} -> {:ok, assign(socket, change_link: {:link, %{form | value: address}})}
      _not_open -> {:ok, socket}
    end
  end

  defp handle("link_change_address", %{"address" => address}, socket) when is_binary(address) do
    %{current_scope: scope, row: row} = socket.assigns

    case Links.link_by_address(scope, row, address) do
      {:ok, _link} ->
        {:read, socket |> assign(change_link: nil) |> focus("link")}

      {:error, :not_held} ->
        nouns = Links.collection_nouns(row.workspace_id)
        collections = SourceComponents.collections(nouns, :or)

        refused(
          socket,
          address,
          gettext("Not in the linked %{collections}.", collections: collections)
        )

      {:error, :already_linked} ->
        refused(socket, address, gettext("Already linked."))

      {:error, _refusal} ->
        {:read, socket}
    end
  end

  defp handle("remove_link", %{"change" => id}, socket) do
    if removable(socket.assigns.change_requests, id),
      do: {:open, assign(socket, change_link: {:remove, id})},
      else: {:ok, socket}
  end

  defp handle("cancel_remove_link", _params, socket) do
    case socket.assigns.change_link do
      {:remove, id} -> {:ok, socket |> assign(change_link: nil) |> focus("#{id}-more-button")}
      _not_open -> {:ok, socket}
    end
  end

  defp handle("confirm_remove_link", _params, socket) do
    %{current_scope: scope, row: row, change_requests: groups} = socket.assigns

    with {:remove, id} <- socket.assigns.change_link,
         %{ref: ref} <- removable(groups, id),
         {:ok, _link} <- Links.remove_link(scope, row, id) do
      {:read,
       socket
       |> assign(change_link: nil, change_unlinked: %{id: id, ref: ref})
       |> focus("link")}
    else
      _refused_or_gone -> {:read, socket |> assign(change_link: nil) |> focus("link")}
    end
  end

  defp handle(_event, _params, socket), do: {:ok, socket}

  defp refused(socket, address, error) do
    {:ok,
     socket
     |> assign(change_link: {:link, %{value: address, error: error}})
     |> focus("link-address")}
  end

  # The line of `groups` with the public id `id` whose link a member may remove, or nil.
  defp removable(groups, id) do
    Enum.find_value(groups, fn %{lines: lines} ->
      Enum.find(lines, &(&1.id == id and &1.linked_by != :run))
    end)
  end

  defp focus(socket, suffix),
    do: update(socket, :change_focus, fn {count, _suffix} -> {count + 1, suffix} end)
end

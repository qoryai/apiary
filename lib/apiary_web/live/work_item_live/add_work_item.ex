defmodule ApiaryWeb.WorkItemLive.AddWorkItem do
  # Add work item: the page that adds a work item to a group (`Apiary.WorkItems.Group`),
  # by the group's number in the workspace. Details of a work item that is in no group
  # leads to it, for a person who may add one (`work_item.link_change`). It lists the work
  # items that can be added (`Apiary.WorkItems.Group.candidates/1`) by number and title; a
  # click adds one and leads back to the group's page. A work item that is not live or is
  # in a group leads back there too, as does an add that changes nothing.
  @moduledoc false

  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :factory
  on_mount {ApiaryWeb.Access, :"work_item.read"}

  alias Apiary.{Access, WorkItems}
  alias Apiary.WorkItems.{Group, State}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:work_items}
      width="read"
    >
      <:crumb navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/work"}>
        {gettext("Work items")}
      </:crumb>
      <:crumb navigate={@back}>{gettext("Work item #%{number}", number: @number)}</:crumb>
      <:crumb>{@page_title}</:crumb>

      <.page_header title={@page_title} />

      <ul id="add-work-item" class="grid gap-1.5 text-[13.5px]/5">
        <li :for={item <- @candidates}>
          <button
            id={"add-work-item-#{item.number}"}
            type="button"
            class="q-link text-left"
            phx-click="add"
            phx-value-number={item.number}
          >
            <span class="q-faint">#{item.number}</span> {item.title}
          </button>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"number" => number}, _session, socket) do
    scope = socket.assigns.current_scope
    row = WorkItems.get_by_number(scope, number) || raise ApiaryWeb.NotFound
    back = ~p"/#{scope.organisation}/#{scope.workspace}/work/#{row.number}"

    if State.live?(row.state) and Access.can?(scope, :"work_item.link_change", row) and
         is_nil(Group.group_of(row)) do
      {:ok,
       assign(socket,
         page_title: gettext("Add work item"),
         row: row,
         number: row.number,
         back: back,
         candidates: Group.candidates(row)
       )}
    else
      {:ok, push_navigate(socket, to: back)}
    end
  end

  @impl true
  def handle_event("add", %{"number" => number}, socket) do
    with {number, ""} <- Integer.parse(number) do
      Group.add(socket.assigns.current_scope, socket.assigns.row, number)
    end

    {:noreply, push_navigate(socket, to: socket.assigns.back)}
  end
end

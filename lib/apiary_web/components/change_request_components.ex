defmodule ApiaryWeb.ChangeRequestComponents do
  # A work item's change requests in Details (`change_requests/1`), from
  # `Apiary.ChangeRequests.for_details/1` (docs/ui.md, "A work item's change requests in
  # Details").
  #
  # Each group starts with its heading, a path or a collection's title as its system
  # sent it. Each line has the icon of its state, its link, then the checks slot and the
  # behind-its-base slot, each only when it applies. The workspace's domain chooses the
  # icons (`Apiary.Lingo.Domain.change_icon/2`); running checks are a dot in every
  # domain. The line has no words for its state: they are its hint, one line for each
  # icon shown, in the icons' order, and the link has the same words after its ref, for
  # a screen reader only. The hint opens on hover, and while the link has keyboard
  # focus: the link is the line's one tab stop, beside the menu.
  #
  # A member who may act (`may_act`) has Link a change request under the list, its inline
  # form, and, on a line that no run of the work item linked, a menu with Remove link and
  # its inline confirmation (`ApiaryWeb.WorkItemLive.ChangeLinks`).
  @moduledoc false
  use ApiaryWeb, :html

  alias Apiary.ExternalText
  alias Apiary.Lingo.Domain
  alias ApiaryWeb.SourceComponents

  @doc false
  attr :id, :string, required: true, doc: "the id of Details, the prefix of the ids here"

  attr :groups, :list,
    required: true,
    doc:
      "`Apiary.ChangeRequests.for_details/1`; an empty list draws nothing, but the link button where `linkable`, and the note"

  attr :noun, :map,
    default: nil,
    doc:
      "what the work item's integration calls a change request, `%{one:, other:}` (`Apiary.Adapters.change_noun/2`): the link of one with no ref"

  attr :workspace, :any, default: nil, doc: "the workspace, whose domain chooses the icons"
  attr :may_act, :boolean, default: false, doc: "whether the reader may link and remove links"

  attr :linkable, :boolean,
    default: false,
    doc: "for an empty list, whether the workspace holds a change request to link"

  attr :open, :any, default: nil, doc: "what is open, `:change_link` of `ChangeLinks`"
  attr :unlinked, :map, default: nil, doc: "`:change_unlinked` of `ChangeLinks`"
  attr :focus, :any, default: {0, nil}, doc: "`:change_focus` of `ChangeLinks`"

  def change_requests(assigns) do
    %{groups: groups, unlinked: unlinked, may_act: may_act} = assigns
    ids = for group <- groups, line <- group.lines, do: line.id

    assigns =
      assign(assigns,
        link: may_act and (groups != [] or assigns.linkable),
        unlinked: if(unlinked && unlinked.id not in ids, do: unlinked)
      )

    ~H"""
    <%= if @groups != [] or @link or @unlinked do %>
      <dt>{gettext("Change requests")}</dt>
      <dd id={"#{@id}-change-requests"} class="q-cr">
        <div :for={group <- @groups} class="q-cr-group">
          <.place heading={group.heading} />
          <%= for line <- group.lines do %>
            <.line
              :if={@open != {:remove, line.id}}
              id={@id}
              line={line}
              noun={@noun}
              workspace={@workspace}
              may_act={@may_act}
            />
            <.remove :if={@open == {:remove, line.id}} id={@id} ref={ref(line.ref, @noun)} />
          <% end %>
        </div>
        <p :if={@unlinked} id={"#{@id}-cr-unlinked"} class="q-cr-note" role="status">
          {gettext("Link to %{ref} removed.", ref: ref(@unlinked.ref, @noun))}
        </p>
        <%= if @link do %>
          <.link_form :if={match?({:link, _form}, @open)} id={@id} form={elem(@open, 1)} />
          <.button
            :if={!match?({:link, _form}, @open)}
            id={"#{@id}-cr-link"}
            type="button"
            size="xs"
            variant="ghost"
            class="q-cr-add"
            phx-click="link_change"
          >
            <.icon name="hero-plus-micro" class="size-3.5" />{gettext("Link a change request")}
          </.button>
        <% end %>
        <span
          :if={elem(@focus, 1)}
          id={"#{@id}-cr-focus-#{elem(@focus, 0)}"}
          hidden
          phx-mounted={JS.focus(to: "##{@id}-cr-#{elem(@focus, 1)}")}
        ></span>
      </dd>
    <% end %>
    """
  end

  attr :heading, :string, default: nil

  @doc false
  # place/1 is the heading of a group of change requests: their place; nothing for nil.
  def place(assigns) do
    ~H"""
    <span :if={@heading} class="q-cr-place q-mono q-faint">
      <.external_text text={@heading} />
    </span>
    """
  end

  attr :id, :string, required: true
  attr :form, :map, required: true

  defp link_form(assigns) do
    ~H"""
    <form
      id={"#{@id}-cr-link-form"}
      class="q-cr-form"
      phx-change="link_change_draft"
      phx-submit="link_change_address"
      novalidate
    >
      <label for={"#{@id}-cr-link-address"}>{gettext("Change request address")}</label>
      <input
        id={"#{@id}-cr-link-address"}
        type="text"
        name="address"
        value={@form.value}
        class={["input input-sm w-full", @form.error && "input-error"]}
        inputmode="url"
        autocomplete="off"
        aria-invalid={@form.error && "true"}
        aria-describedby={@form.error && "#{@id}-cr-link-error"}
        phx-mounted={JS.focus()}
      />
      <p :if={@form.error} id={"#{@id}-cr-link-error"} class="q-cr-error" role="alert">
        {@form.error}
      </p>
      <div class="q-cr-act">
        <.button type="submit" size="xs" variant="primary">{gettext("Link")}</.button>
        <.button type="button" size="xs" phx-click="cancel_link_change">{gettext("Cancel")}</.button>
      </div>
    </form>
    """
  end

  attr :id, :string, required: true
  attr :ref, :string, required: true

  # Remove link's question, in place of the line.
  defp remove(assigns) do
    ~H"""
    <.inline_confirm
      id={"#{@id}-cr-remove"}
      class="q-cr-remove"
      question={gettext("Remove the link to %{ref}?", ref: @ref)}
      cancel={JS.push("cancel_remove_link")}
    >
      <:action>
        <.button
          id={"#{@id}-cr-remove-go"}
          type="button"
          variant="danger"
          size="xs"
          phx-click="confirm_remove_link"
        >
          {gettext("Remove link")}
        </.button>
      </:action>
    </.inline_confirm>
    """
  end

  @doc false
  # ref/2 is the change request as a text names it: its ref, shown as data, or the word for
  # one.
  def ref(ref, noun) do
    case ExternalText.line(ref) do
      none when none in [nil, ""] -> SourceComponents.change_request_label(noun)
      ref -> ref
    end
  end

  @doc false
  # change_request_ref/1 is the icons and the link of one change request, for a place
  # inside a line of text; with `link` false the ref is no link, for a place that is one.
  attr :line, :map, required: true, doc: "a line of `Apiary.ChangeRequests.for_details/1`"
  attr :noun, :map, default: nil, doc: "as in `change_requests/1`"
  attr :workspace, :any, default: nil
  attr :link, :boolean, default: true

  def change_request_ref(assigns) do
    line = assigns.line
    hints = hints(line)
    ref = ref(line.ref, assigns.noun)

    assigns =
      assign(assigns,
        tip: Enum.join(hints, "\n"),
        label: read_aloud(line, assigns.noun),
        ref: ref,
        state: Domain.change_icon(assigns.workspace, line.state),
        checks: line.checks && Domain.change_icon(assigns.workspace, line.checks),
        behind: line.behind && Domain.change_icon(assigns.workspace, :behind)
      )

    ~H"""
    <.tooltip tip={@tip} class="q-cr-tip">
      <.mark mark={@state} />
      <%!-- A url that may not be a link is drawn as text, with the same words. --%>
      <.external_link href={if(@link, do: @line.url)} class="q-wi-tkr">
        <bdi aria-hidden="true">{@ref}</bdi>
        <span class="sr-only">{@label}</span>
      </.external_link>
      <.mark :if={@checks} mark={@checks} />
      <.mark :if={@behind} mark={@behind} />
    </.tooltip>
    """
  end

  attr :id, :string, required: true
  attr :line, :map, required: true
  attr :noun, :map, default: nil
  attr :workspace, :any, default: nil
  attr :may_act, :boolean, required: true

  defp line(assigns) do
    assigns = assign(assigns, :ref, ref(assigns.line.ref, assigns.noun))

    ~H"""
    <div id={"#{@id}-cr-#{@line.id}"} class="q-cr-line">
      <.change_request_ref line={@line} noun={@noun} workspace={@workspace} />
      <.row_menu
        :if={@may_act and @line.linked_by != :run}
        id={"#{@id}-cr-#{@line.id}-more"}
        class="q-cr-more"
        label={gettext("More for %{ref}", ref: @ref)}
      >
        <.menu_item
          id={"#{@id}-cr-#{@line.id}-remove"}
          phx-click="remove_link"
          phx-value-change={@line.id}
        >
          {gettext("Remove link")}
        </.menu_item>
      </.row_menu>
    </div>
    """
  end

  # An icon in its colour; with no icon, while checks run, a dot in its colour.
  attr :mark, :any, required: true

  defp mark(%{mark: {nil, _colour}} = assigns) do
    ~H"""
    <span class={["q-cr-dot", elem(@mark, 1)]}></span>
    """
  end

  defp mark(assigns) do
    ~H"""
    <.icon name={elem(@mark, 0)} class={["size-4 flex-none", elem(@mark, 1)]} />
    """
  end

  # One line for each icon shown, in the icons' order.
  defp hints(line) do
    [hint(line.state), line.checks && hint(line.checks), line.behind && hint(:behind)]
    |> Enum.filter(& &1)
  end

  defp hint(:open), do: pgettext("change request state", "Open, not handed over for review yet")
  defp hint(:handed_over), do: pgettext("change request state", "Open and handed over for review")
  defp hint(:conflicts), do: pgettext("change request state", "Has conflicts with its base")
  defp hint(:running), do: pgettext("change request state", "Checks are running")
  defp hint(:failing), do: pgettext("change request state", "Checks are failing")
  defp hint(:behind), do: pgettext("change request state", "Behind its base")
  defp hint(:accepted), do: pgettext("change request state", "Accepted")
  defp hint(:closed), do: pgettext("change request state", "Closed without being accepted")

  @doc false
  # read_aloud/2 is one change request with its state in words, as its link is read aloud.
  @spec read_aloud(map, map | nil) :: String.t()
  def read_aloud(line, noun) do
    pgettext("change request link, read aloud", "%{ref}: %{state}",
      ref: ref(line.ref, noun),
      state: Enum.join(hints(line), ". ")
    )
  end

  @doc false
  # change_request/1 is one change request's line, as Details draws it, for a list
  # elsewhere (`ApiaryWeb.ChangeRequestListComponents`).
  attr :id, :string, required: true, doc: "the prefix of the line's id"
  attr :line, :map, required: true, doc: "a line of `Apiary.ChangeRequests.for_details/1`"
  attr :noun, :map, default: nil, doc: "as in `change_requests/1`"
  attr :workspace, :any, default: nil

  def change_request(assigns) do
    ~H"""
    <.line id={@id} line={@line} noun={@noun} workspace={@workspace} may_act={false} />
    """
  end

  @doc false
  # state_hint/1 is the hint of one icon: a state, a checks slot, or `:behind`.
  @spec state_hint(Apiary.Lingo.Domain.change_state() | :running) :: String.t()
  def state_hint(state), do: hint(state)
end

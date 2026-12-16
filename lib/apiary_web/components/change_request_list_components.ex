defmodule ApiaryWeb.ChangeRequestListComponents do
  # The Change requests page's row (`change_request_row/1`) and its empty state
  # (`no_change_requests/1`), and the Take in page's change request
  # (`change_request_box/1`) and the comment on it (`comment/1`), from
  # `Apiary.ChangeRequests.Page` (docs/ui.md, The Change requests page).
  #
  # A change request's title and the comment on it are people's texts from another
  # system: they are shown as text, with an unbroken word wrapped, in a row the title on
  # at most two lines and the comment on at most six.
  @moduledoc false
  use ApiaryWeb, :html

  alias Apiary.ExternalText
  alias ApiaryWeb.{ChangeRequestComponents, SourceComponents}

  @doc false
  attr :id, :string, required: true, doc: "the row's DOM id"
  attr :row, :map, required: true, doc: "a row, `t:Apiary.ChangeRequests.Page.row/0`"
  attr :scope, :map, required: true, doc: "the scope of the page"
  attr :now, :any, required: true, doc: "the time the row is drawn at"
  attr :may_link, :boolean, default: false, doc: "whether the reader may link it"

  attr :link, :map,
    default: nil,
    doc: "Link to a work item's form where it is open, `%{value:, error:}`"

  slot :take_in,
    doc: "Take in, given the row: for a seen row that a run can write to and no work item holds"

  def change_request_row(assigns) do
    ~H"""
    <li id={@id} class="q-crl-row">
      <div class="q-crl-main">
        <.head id={@id} row={@row} workspace={@scope.workspace} now={@now} />
        <.comment :if={@row.comment} id={"#{@id}-comment"} comment={@row.comment} now={@now} />
        <p :if={@row.unwritable} id={"#{@id}-reason"} class="q-crl-sub q-crl-reason">
          <.icon name="hero-no-symbol-micro" class="mt-[3px] size-3.5 flex-none" />
          <span>
            {gettext("Qory can't change this %{noun}.",
              noun: SourceComponents.change_request(@row.noun)
            )}
          </span>
        </p>
        <.link_form :if={@link} id={@id} form={@link} />
      </div>
      <div class="q-crl-links">
        <span :if={@row.work_items == [] and @row.origin == :seen} class="text-muted">
          {gettext("Not linked")}
        </span>
        <.link
          :for={work_item <- @row.work_items}
          navigate={~p"/#{@scope.organisation}/#{@scope.workspace}/work/#{work_item.number}"}
          class="q-crl-link"
          title={ExternalText.line(work_item.title)}
        >
          <.icon name="hero-rectangle-stack-micro" class="size-3.5 flex-none text-muted" />
          <span class="text-muted">#{work_item.number}</span>
          <span class="truncate"><.external_text text={work_item.title} /></span>
        </.link>
        <span :if={@row.origin == :run} class="text-xs text-muted">
          {gettext("Opened by its run")}
        </span>
      </div>
      <div class="q-crl-act">
        <%= cond do %>
          <% @row.taken_in -> %>
          <% @row.unwritable -> %>
            <span id={"#{@id}-refused"} class="text-[13px] text-muted">{gettext("Can't take in")}</span>
          <% @row.origin == :seen -> %>
            {render_slot(@take_in, @row)}
          <% true -> %>
        <% end %>
        <.row_menu
          :if={@may_link and @row.origin == :seen}
          id={"#{@id}-more"}
          label={
            gettext("More for %{ref}", ref: ChangeRequestComponents.ref(@row.line.ref, @row.noun))
          }
          title={gettext("More")}
        >
          <.menu_item id={"#{@id}-link"} phx-click="link" phx-value-change={@row.id}>
            {gettext("Link to a work item")}
          </.menu_item>
        </.row_menu>
      </div>
    </li>
    """
  end

  @doc false
  # change_request_box/1 is the change request in a box on the Take in page: as its row
  # starts, then its text, where it has one.
  attr :id, :string, required: true
  attr :take_in, :map, required: true, doc: "`t:Apiary.ChangeRequests.Page.take_in/0`"
  attr :workspace, :any, required: true
  attr :now, :any, required: true, doc: "the time the box is drawn at"

  def change_request_box(assigns) do
    ~H"""
    <div id={@id} class="q-crl-box q-crl-main">
      <.head id={@id} row={@take_in.row} workspace={@workspace} now={@now} />
      <div :if={ExternalText.present_lines(@take_in.body)} class="q-crl-text">
        <SourceComponents.body
          id={"#{@id}-text"}
          body={@take_in.body}
          format={@take_in.body_format}
          item_noun={%{one: SourceComponents.change_request(@take_in.row.noun)}}
        />
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :workspace, :any, required: true
  attr :now, :any, required: true

  # The line that Details has and the title, then the collection, and who opened it and
  # when.
  defp head(assigns) do
    assigns = assign(assigns, :opened, who_and_when(assigns.row.opened, assigns.now))

    ~H"""
    <div class="q-crl-head">
      <ChangeRequestComponents.change_request
        id={@id}
        line={@row.line}
        noun={@row.noun}
        workspace={@workspace}
      />
      <span :if={@row.title} class="q-crl-title" title={ExternalText.line(@row.title)}>
        <.external_text text={@row.title} />
      </span>
    </div>
    <p :if={@row.collection || @opened} class="q-crl-sub">
      <span :if={@row.collection} class="q-mono"><.external_text text={@row.collection} /></span>
      <%= if @opened do %>
        {if @row.collection, do: " · "}<.rich text={@opened} />
      <% end %>
    </p>
    """
  end

  @doc false
  attr :id, :string, required: true
  attr :comment, :map, required: true, doc: "`comment` of `t:Apiary.ChangeRequests.Page.row/0`"
  attr :now, :any, required: true, doc: "the time it is drawn at"

  def comment(assigns) do
    ~H"""
    <div id={@id} class="q-crl-comment">
      <.icon name="hero-chat-bubble-left-micro" class="mt-[3px] size-3.5 flex-none text-muted" />
      <p>
        <span class="text-muted"><.rich text={commented(@comment, @now)} /></span>{" "}
        <.comment_text text={@comment.text} />
      </p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :form, :map, required: true

  defp link_form(assigns) do
    ~H"""
    <form
      id={"#{@id}-link-form"}
      class="q-cr-form q-crl-form"
      phx-change="link_draft"
      phx-submit="link_number"
      novalidate
    >
      <label for={"#{@id}-link-number"}>{gettext("Work item")}</label>
      <input
        id={"#{@id}-link-number"}
        type="text"
        name="number"
        value={@form.value}
        class={["input input-sm w-full", @form.error && "input-error"]}
        placeholder={gettext("Number, such as 7")}
        maxlength="19"
        required
        autocomplete="off"
        aria-invalid={@form.error && "true"}
        aria-describedby={@form.error && "#{@id}-link-error"}
        phx-mounted={JS.focus()}
      />
      <p :if={@form.error} id={"#{@id}-link-error"} class="q-cr-error" role="alert">
        {@form.error}
      </p>
      <div class="q-cr-act">
        <.button type="submit" size="xs" variant="primary">{gettext("Link")}</.button>
        <.button type="button" size="xs" phx-click="cancel_link">{gettext("Cancel")}</.button>
      </div>
    </form>
    """
  end

  # Who opened the change request, and when.
  defp who_and_when(nil, _now), do: nil

  defp who_and_when(%{by: nil, at: at}, now),
    do: gettext("opened %{ago}", ago: Format.time_ago(at, now, case: :inline))

  defp who_and_when(%{by: name, at: at}, now),
    do:
      rich_gettext("%{name} opened it %{ago}",
        name: {:bdi, sent(name)},
        ago: Format.time_ago(at, now, case: :inline)
      )

  defp commented(comment, now) do
    rich_gettext("%{name} commented %{ago}:",
      name: {:b, {:bdi, sent(comment.name)}, "font-medium text-base-content"},
      ago: Format.time_ago(comment.at, now, case: :inline)
    )
  end

  # A name that another system sent, as data.
  defp sent(name), do: ExternalText.sent(name) || ExternalText.marked(name)

  attr :text, :string, required: true

  defp comment_text(assigns) do
    ~H"""
    <bdi phx-no-format class="whitespace-pre-line">{ExternalText.present_lines(@text) || ExternalText.marked(@text)}</bdi>
    """
  end

  @doc false
  attr :id, :string, required: true
  attr :icon, :string, required: true

  attr :connect_path, :any,
    default: nil,
    doc: "where a work source is connected; nil where one is, or the reader may not"

  def no_change_requests(assigns) do
    ~H"""
    <div id={@id} tabindex="-1">
      <.empty_state
        icon={@icon}
        tone="neutral"
        title={gettext("No open change requests")}
      >
        <:actions :if={@connect_path}>
          <.button id={"#{@id}-connect"} variant="primary" navigate={@connect_path}>
            {gettext("Connect a work source")}
          </.button>
        </:actions>
      </.empty_state>
    </div>
    """
  end
end

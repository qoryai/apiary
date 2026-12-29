defmodule ApiaryWeb.MemberComponents do
  # A work item that a member has in a program on their computer
  # (`Apiary.WorkItems.WorkItem.with_member?/1`), as the work item page and the run page of
  # the member's live run show it: who has it and since when, and the button that takes it
  # back from them, **Hand back** for that member and **Free work item** for any other person
  # who may take tickets in, each with its dialog.
  #
  # **The page's part.** `of/2` is the page's `with_member`; its `leaving` is the open dialog,
  # nil while none is. The button sends `"ask_leave"` (`ask/2`), the dialog's Cancel
  # `"keep_with_member"`, and its confirm button `"leave_member"` (`leave/2`), after which
  # the page is read again. Each read of the page reads the open dialog again (`again/2`), so
  # it says what is true now, and closes it once the member has the work item no more. The
  # act is on the work item as the dialog opened on it (`work_item`), so a member who took it
  # since keeps it: the dialog closes, and the page, read again, shows who has it.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.{Access, WorkItems, WorkspaceSetup}
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.{MemberRun, RunEnd}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.{BacklogComponents, Format, NodeComponents, People, SpendDialog}
  alias ApiaryWeb.WorkItemComponents

  @typedoc """
  Who has the work item: its number, the member's name, whether that is the reader (`you`),
  since when, and whether the reader may take it back (`leave`).
  """
  @type t :: %{
          id: String.t(),
          number: pos_integer,
          name: String.t(),
          you: boolean,
          since: DateTime.t(),
          leave: boolean
        }

  # of/2 is who has `work_item`, for the reader of `scope`; nil where no member has it, and
  # for none.
  @spec of(Scope.t(), WorkItem.t() | nil) :: t | nil
  def of(%Scope{} = scope, %WorkItem{} = work_item) do
    if WorkItem.with_member?(work_item) do
      member = person(scope, work_item.member_id)

      Map.merge(member, %{
        id: work_item.member_id,
        number: work_item.number,
        since: work_item.member_since,
        leave: member.you or Access.can?(scope, :"work_item.take_in", scope.workspace)
      })
    end
  end

  def of(_scope, nil), do: nil

  # person/2 is the member with the account `id`, who has or had a run, for the reader of
  # `scope`: the name (`name/1`), and whether that is the reader.
  @spec person(Scope.t(), Ecto.UUID.t() | nil) :: Apiary.Runs.Waiting.member()
  def person(%Scope{user: user}, id),
    do: %{name: name(id), you: user != nil and user.id == id}

  # name/1 is the name of the member with the account `id`, who has or had a run; "Former
  # member" for nil, a deleted account.
  @spec name(Ecto.UUID.t() | nil) :: String.t()
  def name(nil), do: People.former_member()
  def name(id), do: [id] |> People.accounts() |> People.account(id) |> People.short()

  attr :id, :string, default: "work-item-with"
  attr :member, :map, required: true, doc: "`of/2`"
  attr :now, :any, required: true

  # The line of the stage's card: who has the work item since when, and the button.
  def with_line(assigns) do
    ~H"""
    <div id={@id} class="flex flex-wrap items-center justify-between gap-2">
      <span>{since_words(@member, Format.week_time(@member.since, @now))}</span>
      <.leave_button id="work-item-leave" member={@member} />
    </div>
    """
  end

  defp since_words(%{you: true}, time), do: gettext("With you since %{time}", time: time)

  defp since_words(%{name: name}, time),
    do: gettext("With %{member} since %{time}", member: name, time: time)

  attr :id, :string, required: true
  attr :member, :map, required: true, doc: "`of/2`"

  def leave_button(assigns) do
    ~H"""
    <.button :if={@member.leave} id={@id} type="button" size="xs" phx-click="ask_leave">
      {action(@member)}
    </.button>
    """
  end

  defp action(%{you: true}), do: gettext("Hand back")
  defp action(_member), do: gettext("Free work item")

  attr :leaving, :map, required: true, doc: "the page's `leaving`"
  attr :return_to, :string, required: true, doc: "the button's id"

  # The dialog before the member has the work item no more.
  def leave_dialog(assigns) do
    ~H"""
    <SpendDialog.frame
      id="leave-dialog"
      title={question(@leaving.member)}
      action={action(@leaving.member)}
      return_to={@return_to}
      describedby={@leaving.line && "leave-dialog-line"}
      confirm="leave_member"
      cancel="keep_with_member"
    >
      <p :if={@leaving.line} id="leave-dialog-line">{@leaving.line}</p>
    </SpendDialog.frame>
    """
  end

  defp question(%{you: true, number: number}),
    do: gettext("Hand back work item #%{number}?", number: number)

  defp question(%{number: number}), do: gettext("Free work item #%{number}?", number: number)

  # ask/2 opens the dialog for the work item numbered `number`; it stays closed, for the page
  # to be read again, where the reader has nothing to take back from the member that the page
  # shows.
  @spec ask(Phoenix.LiveView.Socket.t(), pos_integer) :: Phoenix.LiveView.Socket.t()
  def ask(%{assigns: %{with_member: shown}} = socket, number) do
    leaving = leaving(socket, number)
    same? = shown != nil and leaving != nil and leaving.member.id == shown.id
    assign(socket, :leaving, if(same?, do: leaving))
  end

  # again/2 reads the open dialog again: it closes once another member, or none, has the
  # work item.
  @spec again(Phoenix.LiveView.Socket.t(), pos_integer) :: Phoenix.LiveView.Socket.t()
  def again(%{assigns: %{leaving: nil}} = socket, _number), do: socket

  def again(%{assigns: %{leaving: %{member: was, work_item: seen}}} = socket, number) do
    case leaving(socket, number) do
      %{member: ^was} = leaving -> assign(socket, :leaving, %{leaving | work_item: seen})
      _other -> assign(socket, :leaving, nil)
    end
  end

  # leave/2 is the dialog's confirm: the member has the work item no more. Where the dialog
  # no longer says what is true, it shows that in place of an act, or closes.
  @spec leave(Phoenix.LiveView.Socket.t(), pos_integer) :: Phoenix.LiveView.Socket.t()
  def leave(%{assigns: %{leaving: nil}} = socket, _number), do: socket

  def leave(%{assigns: %{leaving: shown, current_scope: scope}} = socket, number) do
    case again(socket, number) do
      %{assigns: %{leaving: ^shown}} = socket ->
        left(socket, take_back(scope, shown.member, shown.work_item))

      socket ->
        socket
    end
  end

  # left/2 is the page after the `answer` of the act: with no dialog, and with the reason of
  # a refusal. Another member who has the work item by now is no such reason, as the page,
  # read again, shows them.
  @spec left(Phoenix.LiveView.Socket.t(), :ok | {:error, term}) :: Phoenix.LiveView.Socket.t()
  def left(%{assigns: %{current_scope: scope}} = socket, answer) do
    socket = assign(socket, :leaving, nil)

    case answer do
      :ok -> socket
      {:error, {:work_item_taken, _work_item}} -> socket
      {:error, reason} -> Phoenix.LiveView.put_flash(socket, :error, refused(scope, reason))
    end
  end

  defp take_back(scope, %{you: true}, work_item), do: MemberRun.hand_back(scope, work_item)
  defp take_back(scope, _member, work_item), do: MemberRun.free(scope, work_item)

  defp refused(scope, :forbidden), do: BacklogComponents.take_in_who_may(scope)
  defp refused(_scope, :unavailable), do: WorkItemComponents.store_error()
  defp refused(_scope, _changed), do: WorkItemComponents.send_error(:not_found)

  defp leaving(%{assigns: %{current_scope: scope}}, number) do
    work_item = WorkItems.get_by_number(scope, number)

    case of(scope, work_item) do
      %{leave: true} = member ->
        line = line(member, RunEnd.member_leaving(work_item), scope)
        %{member: member, work_item: work_item, line: line}

      _nothing_to_take_back ->
        nil
    end
  end

  # What happens, each sentence where it is certain: the live run is cancelled, and the stage
  # starts on the one pool that serves the workspace's runs. Nil for neither.
  defp line(member, %{cancelled: cancelled?, stage: stage}, scope) do
    pool = stage && pool(scope.workspace)

    [
      cancelled? && cancelled(member),
      pool && gettext("%{stage} starts on %{pool}.", stage: stage, pool: pool)
    ]
    |> Enum.filter(&is_binary/1)
    |> case do
      [] -> nil
      sentences -> Enum.join(sentences, " ")
    end
  end

  defp cancelled(%{you: true}), do: gettext("Your run is cancelled.")
  defp cancelled(%{name: name}), do: gettext("%{member}'s run is cancelled.", member: name)

  defp pool(workspace) do
    case WorkspaceSetup.serving_pools(workspace) do
      [%{name: name} = pool] when is_binary(name) -> NodeComponents.in_text(pool)
      _none_or_more -> nil
    end
  end
end

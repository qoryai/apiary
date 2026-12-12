defmodule ApiaryWeb.BacklogLive.TakeIn do
  # The take in's dialog (`ApiaryWeb.BacklogComponents.take_in_dialog/1`) for the pages
  # that take a ticket in: the Backlog (`ApiaryWeb.BacklogLive.Index`) and the full ticket
  # (`ApiaryWeb.BacklogLive.Ticket`).
  #
  # **Open.** A press of Take in (`"take_in"`), or of Take in again or Take in here
  # (`"take_in_again"`), opens the dialog and starts nothing (`open/4`). The page keeps
  # the open dialog in its `:take_in` assign, nil while none is open: the ticket and all
  # its comments, read again with the page's scope, the kind of take in, the comment as
  # typed and what the take in starts, nil where it starts no run. A ticket no longer in
  # the Backlog opens nothing and is refused as `:not_found`; a person who may not take a
  # ticket in is told who may.
  #
  # **The comment** is kept as it is typed (`"take_in_change"`), by ticket, in
  # `:take_in_drafts`: Cancel, ×, Escape and a click outside the box close the dialog
  # (`"take_in_cancel"`), and the next press on the same ticket opens it with the same
  # text.
  #
  # **The process version.** While the workspace has a trial, a reader who may pick one
  # (`Apiary.Stages.pick/2`) has the field Process version: Current, chosen, or a trial.
  # What starts follows the pick (`"take_in_change"`).
  #
  # **Confirm** (`"take_in_confirm"`, `confirm/2`) takes the dialog first, so a second
  # submit finds none and a double click takes the ticket in once. It takes the ticket in
  # with the comment (`Apiary.WorkItems.take_in/3`, `take_in_again/3`): on success the page
  # leads to the work item. A comment too long, or with a character a comment may not
  # have, opens the dialog again with the error and the text. Any other refusal is the
  # page's to say, and the text stays kept.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext
  use ApiaryWeb, :verified_routes

  import Phoenix.Component, only: [assign: 2, assign: 3, update: 3]

  alias Apiary.{Access, Processes, Stages, WorkItems}
  alias Apiary.Sources.Backlog
  alias ApiaryWeb.{BacklogComponents, SpendDialog}

  # The most characters a comment has (`Apiary.Sources.Comment.max_member_body/0`).
  @max Apiary.Sources.Comment.max_member_body()

  # mount/1 is the page's assigns before any dialog opens.
  @spec mount(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def mount(socket), do: assign(socket, take_in: nil, take_in_drafts: %{})

  # open/4 opens the dialog of `event`, `"take_in"` or `"take_in_again"`, for the ticket
  # `id`, its focus to go back to the button `return_to` once it closes: `{:ok, socket}`,
  # or `{:refused, refusal}` for the page to say.
  @spec open(Phoenix.LiveView.Socket.t(), String.t(), String.t(), String.t() | nil) ::
          {:ok, Phoenix.LiveView.Socket.t()} | {:refused, term}
  def open(socket, event, id, return_to) do
    scope = socket.assigns.current_scope

    with :ok <- may(scope),
         %{} = ticket <- Backlog.get_ticket(scope, id) do
      kind = kind(event, ticket)
      versions = versions(scope, kind, ticket)

      {:ok,
       assign(socket, :take_in, %{
         kind: kind,
         ticket: ticket,
         comments: Backlog.list_comments(scope, ticket),
         comment: Map.get(socket.assigns.take_in_drafts, ticket.id, ""),
         errors: [],
         return_to: if(is_binary(return_to), do: return_to),
         versions: if(length(versions) > 1, do: versions),
         version: "",
         line: hd(versions).line
       })}
    else
      nil -> {:refused, :not_found}
      {:error, refusal} -> {:refused, refusal}
    end
  end

  # The current process version and each trial the reader may pick, with what the take in
  # starts in it.
  defp versions(scope, kind, ticket) do
    trials =
      if Stages.on?() and Access.can?(scope, :"process.edit", scope.workspace),
        do: Processes.trials(scope.workspace),
        else: []

    # The workflow names, read once for every version's line.
    names = Stages.workflow_names(scope.workspace)

    current = %{
      value: "",
      label: SpendDialog.current_label(),
      line: line(scope, kind, ticket, names)
    }

    [
      current
      | for trial <- trials do
          %{
            value: Integer.to_string(trial.number),
            label: SpendDialog.trial_label(trial.number),
            line: Stages.in_version(trial, fn -> line(scope, kind, ticket, names) end)
          }
        end
    ]
  end

  defp line(scope, kind, ticket, names) do
    SpendDialog.take_in_line(
      BacklogComponents.take_in_action(kind),
      Stages.take_in_starts(scope.workspace, ticket.id),
      scope.workspace,
      names
    )
  end

  defp may(scope) do
    if Access.can?(scope, :"work_item.take_in", scope.workspace),
      do: :ok,
      else: {:error, :forbidden}
  end

  # Take in again names its work item's place: here, or another workspace's (Take in
  # here), where the work item has no number here (`Apiary.Sources.Backlog`), whether or
  # not the person may read the work items there.
  defp kind("take_in", _ticket), do: :take_in
  defp kind(_again, %{work_item: %{number: nil}}), do: :here
  defp kind(_again, _ticket), do: :again

  # change/2 keeps the comment as typed, in the open dialog and for its ticket, and the
  # process version picked.
  @spec change(Phoenix.LiveView.Socket.t(), map) :: Phoenix.LiveView.Socket.t()
  def change(%{assigns: %{take_in: %{} = ask}} = socket, %{"comment" => comment} = params)
      when is_binary(comment) do
    socket
    |> assign(:take_in, picked(%{ask | comment: comment}, params["process_version"]))
    |> update(:take_in_drafts, &Map.put(&1, ask.ticket.id, comment))
  end

  def change(socket, _params), do: socket

  defp picked(%{versions: [_ | _] = versions} = ask, value) do
    case Enum.find(versions, &(&1.value == value)) do
      nil -> ask
      version -> %{ask | version: version.value, line: version.line}
    end
  end

  defp picked(ask, _value), do: ask

  # cancel/1 closes the dialog; the comment stays kept.
  @spec cancel(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def cancel(socket), do: assign(socket, :take_in, nil)

  # confirm/2 takes the ticket of the open dialog in with the comment `params` has:
  # `{:ok, socket, work_item}`, with the dialog closed and the comment no longer kept;
  # `{:open, socket}`, the dialog open again with the comment's error; `{:refused,
  # socket, refusal, id}` for the page to say; `:none` while no dialog is open.
  @spec confirm(Phoenix.LiveView.Socket.t(), map) ::
          {:ok, Phoenix.LiveView.Socket.t(), Apiary.WorkItems.WorkItem.t()}
          | {:open, Phoenix.LiveView.Socket.t()}
          | {:refused, Phoenix.LiveView.Socket.t(), term, String.t()}
          | :none
  def confirm(%{assigns: %{take_in: %{} = ask}} = socket, params) do
    scope = socket.assigns.current_scope
    comment = if is_binary(params["comment"]), do: params["comment"], else: ask.comment
    socket = socket |> assign(:take_in, nil) |> keep(ask.ticket.id, comment)
    ask = picked(ask, params["process_version"])
    attrs = %{comment: comment}

    take_in = fn ->
      if ask.kind == :take_in,
        do: WorkItems.take_in(scope, ask.ticket.id, attrs),
        else: WorkItems.take_in_again(scope, ask.ticket.id, attrs)
    end

    case in_version(scope, ask.version, take_in) do
      {:ok, work_item} ->
        {:ok, update(socket, :take_in_drafts, &Map.delete(&1, ask.ticket.id)), work_item}

      {:error, :comment_too_long} ->
        {:open, assign(socket, :take_in, %{ask | comment: comment, errors: [too_long(comment)]})}

      {:error, %Ecto.Changeset{errors: errors}} when is_list(errors) ->
        case ApiaryWeb.CoreComponents.translate_errors(errors, :comment) do
          [] -> {:refused, socket, :unsaved, ask.ticket.id}
          words -> {:open, assign(socket, :take_in, %{ask | comment: comment, errors: words})}
        end

      {:error, refusal} ->
        {:refused, socket, refusal, ask.ticket.id}
    end
  end

  def confirm(_socket, _params), do: :none

  # The take in, in the trial picked: `:unsaved` for a version that is no trial any more.
  defp in_version(_scope, "", take_in), do: take_in.()

  defp in_version(scope, number, take_in) do
    case Stages.pick(scope, String.to_integer(number)) do
      {:ok, version} -> Stages.in_version(version, take_in)
      {:error, :not_a_trial} -> {:error, :unsaved}
      {:error, _reason} = refused -> refused
    end
  end

  defp keep(socket, id, comment), do: update(socket, :take_in_drafts, &Map.put(&1, id, comment))

  defp too_long(comment),
    do:
      gettext("Shorten the comment to %{max} characters. It has %{count}.",
        max: ApiaryWeb.Format.number(@max),
        count:
          ApiaryWeb.Format.number(comment |> String.trim() |> String.codepoints() |> length())
      )

  # path/2 is the page of the work item a take in made or brought back.
  @spec path(Apiary.Accounts.Scope.t(), Apiary.WorkItems.WorkItem.t()) :: String.t()
  def path(scope, work_item),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"
end

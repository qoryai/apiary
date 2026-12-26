defmodule ApiaryWeb.LiveViewLog do
  @moduledoc """
  LiveViewLog writes the lines a page logs as it mounts, as it handles the parameters of
  its URL and as it handles an event (`MOUNT`, `HANDLE PARAMS` and `HANDLE EVENT`, an
  event of a component's included), in place of `Phoenix.LiveView.Logger`'s, whose
  handlers of those events it detaches at boot (`attach/0`). The lines are the same, at the
  same level (debug, unless a page sets another), but for the values: every value of the
  parameters, and of the session a page mounts with, is written as `[FILTERED]`, and the
  keys, the maps and lists they are nested in, the page's module, the component's and the
  event's name (when it is text) are kept.

  The session holds the token a person is signed in with, and the socket's id, which holds
  that token in base64; the parameters hold what a person typed. `:filter_parameters`
  masks a parameter by its name alone, and `Phoenix.LiveView.Logger` writes the session as
  it is. The `Replied in` lines, and their timing, are still `Phoenix.LiveView.Logger`'s.

  An event's name is written when it is text; a name of another kind, which a client can
  send as LiveView takes it unchecked, is written as `[FILTERED]`.

  A page that falls behind its events writes one warning, with the page, the event's name,
  the time of the event before it and the number of messages that wait (`behind/1`).

  The lines are this module's, so lowering the level of `Phoenix.LiveView.Logger` alone
  no longer shows them: lower `ApiaryWeb.LiveViewLog`'s too. Should the
  `phoenix_live_view` application be restarted after Qory's, LiveView's handlers come
  back and write their lines beside these, until a call of `attach/0` removes them again.
  """

  require Logger

  @filtered "[FILTERED]"

  # The events whose lines are written here.
  @events [
    [:phoenix, :live_view, :mount, :start],
    [:phoenix, :live_view, :handle_params, :start],
    [:phoenix, :live_view, :handle_event, :start],
    [:phoenix, :live_component, :handle_event, :start]
  ]

  @handler_id "apiary-live-view-log"

  # LiveView's client drops the page when an event has no answer after 30 s (PUSH_TIMEOUT).
  @push_timeout_ms 30_000

  @doc """
  attach/0 detaches `Phoenix.LiveView.Logger`'s handlers of the mount, the parameters and
  the events, and attaches this module's, once: attaching it again changes nothing.
  """
  @spec attach() :: :ok
  def attach do
    for event <- @events,
        %{id: id, event_name: ^event} = handler <- :telemetry.list_handlers(event),
        live_view_logger?(handler) do
      :telemetry.detach(id)
    end

    case :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle_event/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  defp live_view_logger?(%{id: {Phoenix.LiveView.Logger, _event}}), do: true

  defp live_view_logger?(%{function: function}) when is_function(function),
    do: Function.info(function, :module) == {:module, Phoenix.LiveView.Logger}

  defp live_view_logger?(_handler), do: false

  @doc false
  # Never raises: a handler that raises is detached, and its lines would stop.
  def handle_event(event, _measurements, metadata, _config) do
    with %{socket: socket} <- metadata,
         level when level not in [nil, false] <- level(event, socket) do
      Logger.log(level, fn -> line(event, metadata) end)
    end

    if :handle_event in event, do: behind(metadata)
    :ok
  catch
    _kind, _reason -> :ok
  end

  # One warning per page, when the messages that wait take longer than the client waits. An
  # event's cost, its render included, is at most the time from its start to the next event's,
  # and counts only while messages wait at both. A person's pause can look the same once, when
  # the message that waited was no event, so the warning needs two such events in a row.
  defp behind(%{socket: socket, event: event}) do
    now = System.monotonic_time(:millisecond)
    {:message_queue_len, waiting} = Process.info(self(), :message_queue_len)

    with {at, before, late?} <- Process.get(@handler_id, {now, 0, false}) do
      ms = now - at
      late_now? = before > 0 and ms * waiting >= @push_timeout_ms
      warn? = late? and late_now?
      Process.put(@handler_id, if(warn?, do: :warned, else: {now, waiting, late_now?}))

      if warn? do
        Logger.warning(
          "#{inspect(socket.view)} is behind at #{event_name(event)}: the event before it " <>
            "took #{ms} ms and #{waiting} messages wait. The browser drops the page after " <>
            "30 s without an answer."
        )
      end
    end
  end

  # The page's level, as LiveView reads it; nil for a mount and for the parameters before
  # the page is connected, which LiveView does not log.
  defp level([_phoenix, :live_view, callback, _start], socket)
       when callback in [:mount, :handle_params] do
    if Phoenix.LiveView.connected?(socket), do: log_level(socket)
  end

  defp level(_event, socket), do: log_level(socket)

  defp log_level(socket), do: Map.get(socket.view.__live__(), :log, :debug)

  # The line, as LiveView writes it, with each value `[FILTERED]`. Should building it fail,
  # the line is its title and `[FILTERED]`.
  defp line(event, metadata) do
    {title, fields} = parts(event, metadata)
    [title | Enum.map(fields, fn {name, value} -> ["\n  ", name, ": ", value] end)]
  catch
    _kind, _reason -> [title(event), " ", @filtered]
  end

  defp parts([_phoenix, :live_view, :mount, _start], metadata) do
    {["MOUNT ", inspect(metadata.socket.view)],
     [{"Parameters", masked(metadata.params)}, {"Session", masked(metadata.session)}]}
  end

  defp parts([_phoenix, :live_view, :handle_params, _start], metadata) do
    {["HANDLE PARAMS in ", inspect(metadata.socket.view)],
     [{"Parameters", masked(metadata.params)}]}
  end

  defp parts([_phoenix, :live_view, :handle_event, _start], metadata) do
    {["HANDLE EVENT ", event_name(metadata.event), " in ", inspect(metadata.socket.view)],
     [{"Parameters", masked(metadata.params)}]}
  end

  defp parts([_phoenix, :live_component, :handle_event, _start], metadata) do
    {["HANDLE EVENT ", event_name(metadata.event), " in ", inspect(metadata.socket.view)],
     [{"Component", inspect(metadata.component)}, {"Parameters", masked(metadata.params)}]}
  end

  # A client sends the event's name, and LiveView takes it unchecked: text is written,
  # anything else is `[FILTERED]`.
  defp event_name(name) when is_binary(name), do: inspect(name)
  defp event_name(_name), do: @filtered

  defp title([_phoenix, :live_view, :mount, _start]), do: "MOUNT"
  defp title([_phoenix, :live_view, :handle_params, _start]), do: "HANDLE PARAMS"
  defp title(_event), do: "HANDLE EVENT"

  defp masked(term), do: term |> mask() |> inspect()

  @doc false
  # A map with its keys kept and each value masked, a list element by element, and any
  # other term, a struct among them, `[FILTERED]`.
  @spec mask(term) :: term
  def mask(%{__struct__: _}), do: @filtered
  def mask(map) when is_map(map), do: Map.new(map, fn {key, value} -> {key, mask(value)} end)
  def mask(list) when is_list(list), do: mask_list(list)
  def mask(_value), do: @filtered

  # Element by element, and an improper list's tail `[FILTERED]`.
  defp mask_list([head | tail]), do: [mask(head) | mask_list(tail)]
  defp mask_list([]), do: []
  defp mask_list(_tail), do: @filtered
end

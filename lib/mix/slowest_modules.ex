defmodule Apiary.SlowestModules do
  @moduledoc false
  # An ExUnit formatter that prints the 30 test modules that took longest, from start to
  # end, as the suite ends. CI's legs that split the suite by time run it beside the usual
  # one (`--formatter ExUnit.CLIFormatter --formatter Apiary.SlowestModules`), to renew
  # .github/test-timings.tsv. Unlike `--slowest-modules`, it leaves trace mode off, so
  # async modules still run side by side, and an async module's time includes theirs.
  #
  # In lib, not test/support, so that it is not a test file; it matches the events as maps,
  # so it compiles where ExUnit is not loaded.
  use GenServer

  @count 30

  @impl true
  def init(_opts), do: {:ok, %{started: %{}, times: []}}

  @impl true
  def handle_cast({:module_started, %{name: name}}, state),
    do: {:noreply, put_in(state.started[name], System.monotonic_time(:millisecond))}

  def handle_cast({:module_finished, %{name: name, file: file, tests: tests}}, state) do
    now = System.monotonic_time(:millisecond)
    {started, starts} = Map.pop(state.started, name, now)
    kind = if Enum.any?(tests, & &1.tags[:async]), do: "async", else: "sync"
    time = {now - started, kind, Path.relative_to_cwd(file), inspect(name)}
    {:noreply, %{state | started: starts, times: [time | state.times]}}
  end

  def handle_cast({:suite_finished, _times}, state) do
    lines =
      for {ms, kind, file, name} <- state.times |> Enum.sort(:desc) |> Enum.take(@count),
          do: "#{ms} ms\t#{kind}\t#{file}\t#{name}\n"

    IO.puts(["\nThe #{@count} slowest test modules, start to end:\n" | lines])
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}
end

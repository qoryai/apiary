defmodule ApiaryWeb.StepOutputController do
  @moduledoc """
  The whole output of one step of a run, as plain text. Not a page. Show all under a
  step's output on the run page opens it in a new tab.

      GET /:org/:workspace/runs/:run_id/steps/:step/output

  `:run_id` is the run's number, as for the run's log (`ApiaryWeb.RunLogController`), and
  `:step` the step's number. Each line is as the run page shows it
  (`Apiary.Runs.Record.plain_line/1`): terminal codes removed, a carriage return starting
  the line over, the spaces at the end trimmed; the empty lines at the end are dropped.
  The answer is `text/plain; charset=utf-8` with `nosniff`, chunked: the output is read
  and sent a page of chunks at a time, so it is never held whole.

  Scoped and allowed as the run's log is: a run of another workspace, a reader that
  `run.read_log` (`Apiary.Access`) refuses, and a number the run has no step of are all
  `404`. A step without output is an empty answer.
  """
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :observability

  alias Apiary.Access
  alias Apiary.Runs.Record

  @page 500

  def show(conn, %{"run_id" => run_id, "step" => step}) do
    with {:ok, scope} <- scope(conn),
         {:ok, run} <- Record.fetch_run(scope, run_id, escalate_point: false),
         true <- Access.can?(scope, :"run.read_log", run) || :error,
         :numbered <- ApiaryWeb.RunAddress.numbered(conn, run_id, run),
         {:ok, number} <- step_number(scope, run, step) do
      send_output(conn, scope, run, number)
    else
      {:redirect, to} ->
        redirect(conn, to: to)

      :error ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(404, gettext("not found"))
    end
  end

  # The pipeline's `fetch_path_scope/2` has resolved the path's organisation and
  # workspace.
  defp scope(conn) do
    case conn.assigns[:current_scope] do
      %{user: %{}, organisation: %{}, workspace: %{}} = scope -> {:ok, scope}
      _ -> :error
    end
  end

  defp step_number(scope, run, step) do
    with {number, ""} <- Integer.parse(step),
         true <- Enum.any?(Record.steps(scope, run), &(&1.step == number)) do
      {:ok, number}
    else
      _ -> :error
    end
  end

  defp send_output(conn, scope, run, number) do
    conn =
      conn
      |> put_resp_content_type("text/plain", "utf-8")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_chunked(200)

    with {:ok, conn, {rest, blank}} <- pages(conn, scope, run, number, 0, {"", 0}),
         {:ok, conn, _blank} <- send_lines(conn, [rest], blank) do
      conn
    else
      {:closed, conn} -> conn
    end
  end

  # Each page of the step's chunks as whole lines. The line the page ends inside is kept
  # for the next page, and so are empty lines until a line with text follows.
  # shortcut: a line with no line feed is held whole until it ends; replace with a
  # cut of such a line when a step's output has one too long to hold.
  defp pages(conn, scope, run, number, after_sequence, {rest, blank}) do
    case Record.step_log(scope, run, number, after: after_sequence, limit: @page) do
      [] ->
        {:ok, conn, {rest, blank}}

      chunks ->
        bytes = IO.iodata_to_binary([rest | Enum.map(chunks, & &1.bytes)])
        {lines, [rest]} = bytes |> :binary.split("\n", [:global]) |> Enum.split(-1)

        case send_lines(conn, lines, blank) do
          {:ok, conn, blank} when length(chunks) == @page ->
            pages(conn, scope, run, number, List.last(chunks).sequence, {rest, blank})

          {:ok, conn, blank} ->
            {:ok, conn, {rest, blank}}

          {:closed, conn} ->
            {:closed, conn}
        end
    end
  end

  # Sends each line with text, after the `blank` empty lines before it, and counts the
  # empty lines after the last, which are sent only once a line with text follows.
  defp send_lines(conn, lines, blank) do
    {text, blank} =
      Enum.reduce(lines, {[], blank}, fn line, {text, blank} ->
        case Record.plain_line(line) do
          "" -> {text, blank + 1}
          plain -> {[text, String.duplicate("\n", blank), plain, "\n"], 0}
        end
      end)

    case if(text == [], do: {:ok, conn}, else: chunk(conn, text)) do
      {:ok, conn} -> {:ok, conn, blank}
      {:error, _closed} -> {:closed, conn}
    end
  end
end

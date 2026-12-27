defmodule ApiaryWeb.RunLive.Ending do
  @moduledoc """
  The item of a run's timeline that the run ended on: a failed result, a failed turn or a
  failed call. The run page names it under "How it ended" and marks it as failed, and the
  runs list's preview marks the same one.
  """

  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.RichText, only: [plain_text: 1]

  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches
  alias Apiary.ExternalText
  alias Apiary.Runs.{Preparation, Record, Run}
  alias Apiary.Access
  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.PreparationComponents
  alias ApiaryWeb.RunLive.Concealed

  @kinds [:result, :turn_failed, :tool]

  @doc """
  The item that ended `run`, of its timeline's `index`, as `%{seq, text}`, with `rich` where
  its text has inline marks. Nil for a run that did not end badly, one whose agent ended
  it with the verdict `escalate` (`Run.escalated_end?/1`), one that a failed step of its
  preparation or an image that was not saved ended, and one with no such item.
  """
  @spec of_items(Scope.t(), Run.t(), map, Preparation.t()) :: map | nil
  def of_items(scope, run, index, preparation) do
    with true <- run.state in Run.ended_badly_states(),
         nil <- Preparation.stop_line(preparation),
         nil <- PreparationComponents.built_line(preparation),
         false <- Run.escalated_end?(run),
         [_ | _] = candidates <- candidates(index, preparation) do
      log? = Access.can?(scope, :"run.read_log", run)

      scope
      |> Record.items(run, candidates)
      |> Enum.reverse()
      |> Enum.find_value(&ending_of(&1, log?))
    else
      _none -> nil
    end
  end

  @doc """
  The sequence of the item that ended `run`, for a page without the run's preparation,
  which is read only where an item can have ended it; nil for none, and for a run whose
  work was queued again for its image.
  """
  @spec seq(Scope.t(), Run.t(), map) :: integer | nil
  def seq(scope, run, index) do
    if run.state in Run.ended_badly_states() and Enum.any?(index.items, &(&1.kind in @kinds)) and
         not Dispatches.requeued_for_image?(run) do
      ending = of_items(scope, run, index, Preparation.read(scope, run, log: false))
      ending[:seq]
    end
  end

  @doc "Whether the light item `item` is, or is a part of, the one with the sequence `ending`."
  @spec of_item?(map, integer | nil) :: boolean
  def of_item?(item, ending), do: ending != nil and call_seq(item) == ending

  @doc """
  The sequence of a light item in the index: a call's result drawn apart in the Transcript
  has the result's sequence (`ApiaryWeb.TranscriptComponents.lines/3`).
  """
  @spec call_seq(map) :: integer | nil
  def call_seq(%{part: :result, start_seq: seq}) when is_integer(seq), do: seq
  def call_seq(%{seq: seq}), do: seq

  defp candidates(index, preparation) do
    {kinds, last} =
      if Preparation.push_failed?(preparation),
        do: {[:result, :turn_failed], 1},
        else: {@kinds, 12}

    index.items |> Enum.filter(&(&1.kind in kinds)) |> Enum.take(-last)
  end

  defp ending_of(%{kind: :result, outcome: outcome, text: text} = item)
       when outcome != "success" and is_binary(text) and text != "" do
    # The agent's last message, with its inline marks.
    rich =
      text
      |> ExternalText.lines()
      |> String.trim()
      |> String.slice(0, 400)
      |> Markdown.inline()

    case rich |> plain_text() |> one_line() do
      "" -> ending(item, text)
      line -> item |> ending(line) |> Map.put(:rich, rich)
    end
  end

  defp ending_of(%{kind: :turn_failed} = item) do
    case item[:error] || item[:message] do
      text when is_binary(text) and text != "" -> ending(item, text)
      _ -> nil
    end
  end

  defp ending_of(%{kind: :tool, status: :failed} = item) do
    tool = shown_sent(item.tool)

    text =
      if is_binary(item.summary) and item.summary != "",
        do: gettext("%{tool} failed: %{summary}", tool: tool, summary: shown_sent(item.summary)),
        else: gettext("%{tool} failed", tool: tool)

    ending(item, text)
  end

  defp ending_of(_item), do: nil

  # For a reader who may not read the log, the ending is chosen as for any reader and keeps
  # its item, but none of the session's text: a failed tool keeps its name, a result or a
  # failed turn only the way to it (`ApiaryWeb.RunLive.Concealed`).
  defp ending_of(item, true), do: ending_of(item)

  defp ending_of(item, false) do
    case ending_of(item) do
      nil -> nil
      _ending when item.kind == :tool -> item |> Concealed.item() |> ending_of()
      ending -> %{seq: ending.seq, text: nil}
    end
  end

  # The item's words are texts the runtime sent, shown as one is
  # (`Apiary.ExternalText.lines/1`), on one line. Words with nothing left to show are
  # marked (`Apiary.ExternalText.marked/1`), since the item sent them: the ending names
  # this item, never the one before it.
  defp ending(item, text) do
    line =
      case text |> ExternalText.lines() |> one_line() do
        "" -> text |> ExternalText.marked() |> one_line()
        line -> line
      end

    %{seq: item.seq, text: line}
  end

  defp one_line(text),
    do: text |> String.replace(~r/\s+/u, " ") |> String.trim() |> String.slice(0, 400)

  defp shown_sent(text) when is_binary(text) and text != "",
    do: ExternalText.present(text) || ExternalText.marked(text)

  defp shown_sent(""), do: nil
  defp shown_sent(text), do: text
end

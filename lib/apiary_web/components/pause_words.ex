defmodule ApiaryWeb.PauseWords do
  @moduledoc false

  # The words of a paused run (`Apiary.Dispatches.Pause`), as the run page and the work
  # item's pages show it, in rich text (`ApiaryWeb.RichText`): its state, "Stopped"; why it
  # ended, "usage limit" or "access refused" (`ApiaryWeb.RunComponents.reason_words/1`);
  # and, where a run continues it, "Continues in run 15", the number a link to that run's
  # page at `path`. The run that continues it keeps its number whatever its state, a
  # cancelled one too.

  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.RichText, only: [rich_gettext: 2]

  alias ApiaryWeb.RunComponents

  @doc """
  The parts of a paused run's line, each an item of a row: "Stopped", the reason, and
  "Continues in run N" where a run continues it.
  """
  @spec parts(Apiary.Dispatches.Pause.t(), String.t() | nil) :: list
  def parts(pause, path) do
    Enum.reject(
      [
        RunComponents.state_label("paused"),
        RunComponents.reason_words(%{reason: pause.reason}),
        continues(pause, path)
      ],
      &is_nil/1
    )
  end

  @doc """
  The parts of `parts/2` in one line, "Stopped · usage limit · Continues in run 15", for a
  place that shows one text.
  """
  @spec line(Apiary.Dispatches.Pause.t(), String.t() | nil) :: list
  def line(pause, path), do: pause |> parts(path) |> Enum.intersperse(" · ")

  @doc """
  "Continues in run N" where a run continues the paused run, nil where none does.
  """
  @spec continues(Apiary.Dispatches.Pause.t(), String.t() | nil) :: list | nil
  def continues(%{number: number}, path) when is_integer(number),
    do: rich_gettext("Continues in run %{number}", number: number(number, path))

  def continues(_pause, _path), do: nil

  defp number(number, nil), do: Integer.to_string(number)
  defp number(number, path), do: {:link, path, Integer.to_string(number)}
end

defmodule Apiary.LastBackup do
  @moduledoc """
  The time of the server's last good backup, for Instance settings › General
  (`ApiaryWeb.InstanceLive.General`), which shows it only when it is too old.

  The server's backup writes it to the file `QORY_LAST_BACKUP_FILE` is set to: one line,
  the time in UTC, such as `2026-12-27T02:14:05Z`. Qory Apiary only reads the file, each
  time the page asks. No variable, no file, or a file with anything else in it is no known
  backup: nothing shows, and nothing is logged.
  """

  @max_age_hours 48

  @doc """
  too_old/1 is the time of the last backup when it is more than 48 hours before `now`,
  else nil: for a newer one, one after `now`, and none known.
  """
  @spec too_old(DateTime.t()) :: DateTime.t() | nil
  def too_old(now \\ DateTime.utc_now()) do
    with path when is_binary(path) <- Application.get_env(:apiary, :last_backup_file),
         {:ok, content} <- File.read(path),
         {:ok, at, _offset} <- content |> String.trim() |> DateTime.from_iso8601(),
         true <- DateTime.before?(at, DateTime.add(now, -@max_age_hours, :hour)) do
      at
    else
      _ -> nil
    end
  end
end

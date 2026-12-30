defmodule Apiary.LastBackupTest do
  @moduledoc """
  The time of the server's last backup (`Apiary.LastBackup`), from the file its backup
  writes: given only when it is more than 48 hours old, and nil, with nothing logged, for
  every other file.
  """
  # Not async: the file's path is in the application's environment.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Apiary.LastBackup

  @moduletag :tmp_dir

  @now ~U[2026-12-29 02:14:05Z]

  setup %{tmp_dir: dir} do
    file = Path.join(dir, "last-backup")
    Application.put_env(:apiary, :last_backup_file, file)
    on_exit(fn -> Application.delete_env(:apiary, :last_backup_file) end)
    %{file: file}
  end

  # What too_old/1 returns for a file with `content`; it logs nothing.
  defp too_old(file, content) do
    File.write!(file, content)
    quiet(fn -> LastBackup.too_old(@now) end)
  end

  defp quiet(fun) do
    {result, log} = with_log(fun)
    assert log == ""
    result
  end

  test "is the time in the file when it is more than 48 hours old", %{file: file} do
    assert too_old(file, "2026-12-27T02:14:04Z\n") == ~U[2026-12-27 02:14:04Z]
  end

  test "is nil for a time within 48 hours", %{file: file} do
    assert too_old(file, "2026-12-27T02:14:05Z\n") == nil
    assert too_old(file, "2026-12-29T02:14:05Z\n") == nil
  end

  test "is nil for a time in the future", %{file: file} do
    assert too_old(file, "2027-01-29T02:14:05Z\n") == nil
  end

  test "is nil without the variable" do
    Application.put_env(:apiary, :last_backup_file, nil)
    assert quiet(fn -> LastBackup.too_old(@now) end) == nil
  end

  test "is nil without the file", %{file: file} do
    refute File.exists?(file)
    assert quiet(fn -> LastBackup.too_old(@now) end) == nil
  end

  test "is nil for an empty file", %{file: file} do
    assert too_old(file, "") == nil
    assert too_old(file, "\n") == nil
  end

  test "is nil for a line that is no time", %{file: file} do
    for line <- ["backup failed", "2026-12-20", "2026-12-20T25:14:05Z", <<0xFF, 0xFE>>] do
      assert too_old(file, line) == nil, inspect(line)
    end
  end
end

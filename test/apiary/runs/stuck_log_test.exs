defmodule Apiary.Runs.StuckLogTest do
  # The dictionary is the test process's alone.
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Apiary.Runs.StuckLog

  @id "6f2b1a6e-0d6c-4c4e-9a53-2b8f4f0f9a10"
  @other "0a8c9d1e-5b7f-4e2a-8c3d-1f6e9b2a7c45"

  # Whether the call wrote the line of `key`. The capture also has the lines of tests that
  # run at the same time.
  defp wrote?(key, detail, at) do
    line = "stuck #{inspect(key)}"
    capture_log(fn -> StuckLog.log(:error, key, detail, fn -> line end, at) end) =~ line
  end

  test "writes a run's line once an hour, and again when its detail changes" do
    assert wrote?({:lose, @id}, RuntimeError, 0)
    refute wrote?({:lose, @id}, RuntimeError, 15)
    refute wrote?({:lose, @id}, RuntimeError, 3599)
    assert wrote?({:lose, @id}, ArgumentError, 3600)
    refute wrote?({:lose, @id}, ArgumentError, 7199)
    assert wrote?({:lose, @id}, ArgumentError, 7200)
  end

  test "keeps each kind of line and each run apart" do
    assert wrote?({:lose, @id}, nil, 0)
    assert wrote?({:stage, @id}, nil, 0)
    assert wrote?({:lose, @other}, nil, 0)
    assert wrote?({:settle, @id}, nil, 10)
    assert map_size(StuckLog.lines()) == 4
  end

  test "makes no line it does not write" do
    capture_log(fn -> StuckLog.log(:error, {:lose, @id}, nil, fn -> "first" end, 0) end)
    StuckLog.log(:error, {:lose, @id}, nil, fn -> flunk("made a line it did not write") end, 1)
  end

  test "drops a run's entry once it is no longer stuck, and every entry an hour old" do
    assert wrote?({:lose, @id}, nil, 0)
    assert wrote?({:stage, @other}, nil, 1800)
    StuckLog.clear({:lose, @id})
    assert Map.keys(StuckLog.lines()) == [{:stage, @other}]
    assert wrote?({:lose, @id}, nil, 1801)

    # An hour after the stage line, the next line drops it; the newer line stays.
    assert wrote?({:settle, @id}, nil, 5400)
    assert Enum.sort(Map.keys(StuckLog.lines())) == [{:lose, @id}, {:settle, @id}]

    StuckLog.clear({:lose, @id})
    StuckLog.clear({:settle, @id})
    assert StuckLog.lines() == %{}
    assert Process.get(StuckLog) == nil
  end
end

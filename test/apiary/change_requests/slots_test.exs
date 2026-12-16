defmodule Apiary.ChangeRequests.SlotsTest do
  # What a change request's line shows, from its row, the kinds of its open records and
  # the handed-over value last written: each state, each case of the checks, behind its
  # base, and nothing but the state once the row ended.
  use ExUnit.Case, async: true

  alias Apiary.ChangeRequests.{ChangeRequest, Slots}

  @open %ChangeRequest{state: :open}
  @conflicted "change.conflicted"
  @failed "change.checks_failed"
  @running "change.checks_running"
  @out_of_date "change.out_of_date"

  describe "the state" do
    test "open, until it is written as handed over" do
      assert Slots.of(@open, [], false) == %{state: :open, checks: nil, behind: false}
      assert Slots.of(@open, [], true).state == :handed_over
    end

    test "conflicts while that record is open, handed over or not" do
      assert Slots.of(@open, [@conflicted], false).state == :conflicts
      assert Slots.of(@open, [@conflicted], true).state == :conflicts
    end

    test "accepted and closed, whatever else is open" do
      for ended <- [:accepted, :closed], handed_over <- [false, true] do
        assert Slots.of(
                 %ChangeRequest{state: ended},
                 [@conflicted, @failed, @running, @out_of_date],
                 handed_over
               ) == %{state: ended, checks: nil, behind: false}
      end
    end

    test "a kind that has no slot changes nothing" do
      assert Slots.of(@open, ["change.review_commented", "change.handed_over"], false) ==
               %{state: :open, checks: nil, behind: false}
    end
  end

  describe "the checks" do
    test "running, failing, and failing when both are open" do
      assert Slots.of(@open, [@running], false).checks == :running
      assert Slots.of(@open, [@failed], false).checks == :failing
      assert Slots.of(@open, [@running, @failed], false).checks == :failing
    end

    test "beside any state of an open row" do
      assert %{state: :conflicts, checks: :running} =
               Slots.of(@open, [@conflicted, @running], false)

      assert %{state: :handed_over, checks: :failing} = Slots.of(@open, [@failed], true)
    end
  end

  test "behind its base while that record is open, beside the checks" do
    assert Slots.of(@open, [@out_of_date], false) == %{state: :open, checks: nil, behind: true}

    assert Slots.of(@open, [@out_of_date, @running], true) ==
             %{state: :handed_over, checks: :running, behind: true}
  end
end

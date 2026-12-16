defmodule Apiary.ChangeRequests.Slots do
  # What a change request's line shows (`Apiary.ChangeRequests.for_details/1`): its state,
  # its checks, and whether it is behind its base. Each is a state of
  # `Apiary.Lingo.Domain.change_icon/2`.
  #
  #   * **State:** `:accepted` or `:closed` for a row that ended; else `:conflicts` while a
  #     `change.conflicted` record of it is open; else `:handed_over` when it was last
  #     written as handed over; else `:open`.
  #   * **Checks:** `:failing` while a `change.checks_failed` record is open; else
  #     `:running` while a `change.checks_running` record is open; else nil. An adapter
  #     may send both kinds, and failing is shown.
  #   * **Behind:** whether a `change.out_of_date` record is open.
  #
  # Checks and behind are of an open row only: a record that opens after the row ended
  # shows nothing.
  @moduledoc false

  alias Apiary.ChangeRequests.ChangeRequest

  @typedoc "What a line shows: its state, its checks, and whether it is behind its base."
  @type t :: %{
          state: :open | :handed_over | :conflicts | :accepted | :closed,
          checks: :failing | :running | nil,
          behind: boolean
        }

  @doc """
  of/3 is the slots of `row`, from `kinds`, the kinds of its open records, and
  `handed_over`, the value last written to its change request.
  """
  @spec of(ChangeRequest.t(), [String.t()], boolean) :: t
  def of(%ChangeRequest{state: :open}, kinds, handed_over) when is_list(kinds) do
    %{
      state: state(kinds, handed_over),
      checks: checks(kinds),
      behind: "change.out_of_date" in kinds
    }
  end

  def of(%ChangeRequest{state: ended}, _kinds, _handed_over)
      when ended in [:accepted, :closed],
      do: %{state: ended, checks: nil, behind: false}

  defp state(kinds, handed_over) do
    cond do
      "change.conflicted" in kinds -> :conflicts
      handed_over -> :handed_over
      true -> :open
    end
  end

  defp checks(kinds) do
    cond do
      "change.checks_failed" in kinds -> :failing
      "change.checks_running" in kinds -> :running
      true -> nil
    end
  end
end

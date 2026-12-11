defmodule Apiary.Dispatches.Pause do
  @moduledoc false

  # A paused run as the pages show it (`ApiaryWeb.PauseWords`): a registered run that its
  # gateway ended at its model keys' limit (`Apiary.Runs.Run.paused?/1`), and the run that
  # continues it (`Apiary.Dispatches.requeue_for_pause/3`).
  #
  # A run whose provider refused every model key it had (`failed` with
  # `model_key_unauthorized`) is in the map too, with no run that continues it.
  # `of/1` is, for each paused run of `run_ids` (`runs.id`), `%{reason: code | nil, number:
  # n | nil, workspace_id: id | nil}`: why the run ended (`runs.exit_reason`, such as
  # `model_key_limit` or `model_key_switch`), and the run number and workspace of the run
  # that continues it, whatever that run's state, nil for a paused run that no run
  # continues, such as a run whose work item left Explore. Any other run is not in the map.
  # `of_public_ids/1` is the same by the runs' public ids (`rn_…`).

  import Ecto.Query, only: [dynamic: 2, from: 2]

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Repo
  alias Apiary.Runs.Run
  alias Apiary.Stages.StopCause

  @type t :: %{
          reason: String.t() | nil,
          number: pos_integer | nil,
          workspace_id: Ecto.UUID.t() | nil
        }

  @spec of([Ecto.UUID.t()]) :: %{optional(Ecto.UUID.t()) => t}
  def of(run_ids) when is_list(run_ids), do: read(:id, run_ids)

  @spec of_public_ids([String.t()]) :: %{optional(String.t()) => t}
  def of_public_ids(public_ids) when is_list(public_ids), do: read(:public_id, public_ids)

  defp read(_key, []), do: %{}

  defp read(key, values) do
    Repo.all(
      from r in Run,
        as: :run,
        left_join: d in DispatchRun,
        on: d.id == r.dispatch_run_id,
        left_join: c in DispatchRun,
        on: c.continues_id == d.id,
        left_join: next in Run,
        on: next.dispatch_run_id == c.id,
        where: field(r, ^key) in ^Enum.uniq(values),
        # A run that exited failed as its provider refused every model key it had: stored
        # failed, it reads Stopped with its reason, as a paused run that no run continues.
        where: ^dynamic([run: r], r.state == "paused" or ^StopCause.refused_condition()),
        select:
          {field(r, ^key),
           %{reason: r.exit_reason, number: next.number, workspace_id: next.workspace_id}}
    )
    |> Map.new()
  end

  @doc false
  @spec of_run(Run.t() | nil) :: t | nil
  def of_run(%Run{id: id, state: "paused"}), do: Map.get(of([id]), id)
  def of_run(_run), do: nil
end

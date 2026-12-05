defmodule ApiaryWeb.RunPaths do
  @moduledoc false
  # The path of a run's page, for a page that names runs of one or more workspaces: a
  # run's number links its page only where the reader may read the runs of the run's
  # workspace (`run.read`, asked with the scope's person in that workspace).

  use ApiaryWeb, :verified_routes

  alias Apiary.{Access, Organisations}

  # readable/2 is the workspaces of `ids` where the reader may read runs, by id.
  @doc false
  @spec readable(Apiary.Accounts.Scope.t(), [Ecto.UUID.t() | nil]) :: %{
          Ecto.UUID.t() => Apiary.Organisations.Workspace.t()
        }
  def readable(scope, ids) do
    case ids |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [] ->
        %{}

      ids ->
        for workspace <- Organisations.list_workspaces(scope),
            workspace.id in ids,
            Access.can?(%{scope | workspace: workspace}, :"run.read", workspace),
            into: %{},
            do: {workspace.id, workspace}
    end
  end

  # run_path/2 is the path of the run's page; nil where the run has no number yet, or the
  # reader may not read runs in its workspace. `ctx` has the scope and `readable/2`'s
  # workspaces.
  @doc false
  @spec run_path(map, map) :: String.t() | nil
  def run_path(ctx, %{number: number, workspace_id: workspace_id}) when is_integer(number) do
    case Map.get(ctx.readable, workspace_id) do
      nil -> nil
      workspace -> ~p"/#{ctx.scope.organisation}/#{workspace}/runs/#{number}"
    end
  end

  def run_path(_ctx, _run), do: nil

  # run_ref/0 matches a run's number after "run ", the "#15" of "run #15"
  # (`Apiary.Runs.Run.number_ref/1`), at most 18 digits, so the number fits the `bigint`
  # of a run's number; a longer number stays text.
  @doc false
  @spec run_ref() :: Regex.t()
  def run_ref, do: ~r/(?<=\brun )#\d{1,18}(?!\d)/
end

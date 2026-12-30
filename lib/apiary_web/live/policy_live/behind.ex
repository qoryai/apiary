defmodule ApiaryWeb.PolicyLive.Behind do
  @moduledoc """
  The running runs that still follow an older policy than the one in force: what each last
  reported against what it would be answered now, for a run that has had two heartbeats to
  reload it. The configuration in force is `security`'s: a page of an instance without it
  asks nothing here.
  """

  alias Apiary.Accounts.Scope
  alias Apiary.Policy
  alias Apiary.Runs.Run
  alias ApiaryWeb.ConnectionLive.Rules
  alias ApiaryWeb.RunComponents

  # How many heartbeat intervals the policy is in force before a run on another is behind.
  @intervals 2

  @type version :: %{n: pos_integer, path: String.t() | nil}

  @type t :: %{
          run: Run.t(),
          in_force: version,
          reported: version | nil,
          at: DateTime.t(),
          compare: String.t() | nil
        }

  @doc """
  The runs of `runs`, alive ones of the scope's workspace, that are behind, the policy put
  in force last first: each with the version it follows (nil for a configuration the
  workspace doesn't have), the version in force, since when, and the page of what changed.
  A run whose heartbeats stopped is not among them: it reloads nothing until they resume.
  """
  @spec list(Scope.t(), [Run.t()], DateTime.t()) :: [t]
  def list(%Scope{} = scope, runs, %DateTime{} = now) do
    scope
    |> differing(Enum.filter(runs, &is_binary(&1.reported_run_configuration_digest)))
    |> Enum.filter(fn {run, in_force, _reported, _holder} ->
      DateTime.diff(now, in_force.rendered_at, :second) > @intervals * RunComponents.beat(run) and
        is_nil(RunComponents.quiet_for(run, now))
    end)
    |> Enum.map(fn {run, in_force, reported, holder} ->
      %{
        run: run,
        in_force: version(scope, in_force, holder),
        reported: reported && version(scope, reported, holder),
        at: in_force.rendered_at,
        compare: compare_path(scope, in_force, reported, holder)
      }
    end)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
  end

  defp differing(_scope, []), do: []

  defp differing(scope, runs) do
    holders = runs |> Enum.map(& &1.target_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    versions = Policy.newest_versions(scope, [nil | holders])
    targets = Map.new(holders, &{&1, target(scope, &1)})

    # A run given a composed document reports its digest: it is behind when it is not
    # what the run would be answered now, and its version is the configuration it was
    # composed from.
    composed =
      Policy.policy_digests(scope, Enum.map(runs, & &1.reported_run_configuration_digest))

    for run <- runs,
        in_force = versions[run.target_id] || versions[nil],
        digest = run.reported_run_configuration_digest,
        answered(scope, run, in_force) != digest do
      holder = run.target_id && targets[run.target_id]

      reported =
        case Policy.configuration_for_digest(scope, holder, Map.get(composed, digest, digest)) do
          {:ok, configuration} -> configuration
          _ -> nil
        end

      {run, in_force, reported, holder}
    end
  end

  # What the run would be answered now: the version in force, composed for a run that may
  # be given a composed document (one given an image, one whose start was kept, or a run
  # of the queue, which may build its environment image); the version's digest for any
  # other, read without its document.
  defp answered(scope, run, in_force) do
    if run.configured_image || run.started_image_from || run.dispatch_run_id,
      do: Policy.answered_digest(scope, run) || in_force.digest,
      else: in_force.digest
  end

  defp target(scope, id) do
    case Policy.get_target(scope, id) do
      {:ok, target} -> target
      _ -> nil
    end
  end

  defp version(scope, configuration, holder),
    do: %{n: configuration.version, path: path(scope, configuration, holder, %{})}

  # A target's version is on its Policy tab: `holder` is the run's target, the one target
  # a run's versions are of; no path when it could not be read.
  defp path(_scope, %{target_id: id}, nil, _query) when not is_nil(id), do: nil

  defp path(scope, %{target_id: id, version: n}, holder, query),
    do: Rules.version_path(scope, id && holder, n, query)

  # Two versions of one holder are compared; else the one in force is shown.
  defp compare_path(scope, %{target_id: id} = in_force, %{target_id: id} = reported, holder),
    do: path(scope, in_force, holder, %{"compare" => reported.version})

  defp compare_path(scope, in_force, _reported, holder), do: path(scope, in_force, holder, %{})
end

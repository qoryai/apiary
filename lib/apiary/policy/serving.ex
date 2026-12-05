defmodule Apiary.Policy.Serving do
  @moduledoc """
  The run configuration as the wire reads it: for the gateway, which has an access key's
  workspace and no user. Everything the gateway names is untrusted: its labels are bounded
  strings, read by the workspace's domain (`Apiary.Lingo.Domain`) and compared to stored
  ones, nothing more. The key comes with its workspace, domain included, read in the one
  query that verifies it (`Apiary.AccessKeys.fetch_for_verification/1`), so naming the
  target costs no separate read.

  A workspace with no row yet (`Apiary.Policy.managed?/1`) serves no run configuration:
  `fetch/3` is `{:error, :unmanaged}`,
  `digest_for/4` is nil, and nothing is rendered from here: the workspace's machines use
  their local policy, from their `forager.yaml`. The same holds for every workspace on an
  instance without the `security` feature (`Apiary.Features.on?/1`): nothing is served,
  and the policy is absent from the contract. What a level below the instance shows changes
  nothing here: the key's scope answers as the instance.

  `fetch/3` is the run endpoint's (`Apiary.Runs.Registration`), for a registration and a
  reload: the stored bytes and their digest for the run's target, the baseline's for a
  target the workspace does not know or that has no rules. A run of a workspace's queue
  has its work item's or its collection's target, by adapter and collection ref; any
  other run has the target its labels name. A managed
  workspace always has a baseline, and nothing here renders anything.

  `digest_for/4` is the events endpoint's, on the path the receiver answers from, so it
  reads and never renders: the digest in force for the run's target, after the read
  that says the workspace is managed. Each is a read of an index; a target without a
  separate configuration costs one more, for the baseline's. A run's target is known
  once its start is projected, which is after the receiver answers; until then it is
  taken from the start event when the batch holds it, and a run that names none yet (its
  batches held no start so far) is answered the digest it reported when that is one in force in the workspace, the
  baseline's otherwise. A gateway that is told a digest it does not hold fetches again, so
  the answer errs towards the digest it holds only while the target is unknown, and the
  next batch says the truth.

  A run whose answers are composed for it (`Apiary.Policy.ComposedConfiguration`: a run
  given an image at its attach, or a run of a workspace whose policy sets an image) is
  answered the digest of the document composed from the configuration in force, as its
  reload is given it: computed, never stored here. So the run reloads only when the
  policy changes, and is given the same image each time. A reported digest of a document
  composed from a configuration in force is in force too.
  """

  import Ecto.Query, warn: false

  alias Apiary.Access
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Policy
  alias Apiary.Policy.{ComposedConfiguration, RunConfiguration}
  alias Apiary.Repo
  alias Apiary.Runs.{Batch, Run, Target}

  @digest ~r/\Asha256=[0-9a-f]{64}\z/
  @started "dev.qory.run.started"

  @doc """
  The run configuration in force for the key's workspace and a run's target. A run of a
  workspace's queue, `dispatch_run_id`, has the target the projector gives it
  (`Apiary.Runs.Target.dispatched_id/2`). Any other run, `dispatch_run_id` nil, has the
  target its `labels` name, by the workspace's domain. `labels` is untrusted, any map: a
  label that is not a string names nothing.
  """
  @spec fetch(AccessKey.t(), term, Ecto.UUID.t() | nil) ::
          {:ok, RunConfiguration.t()} | {:error, term}
  def fetch(
        %AccessKey{organisation_id: organisation_id, workspace_id: workspace_id} = key,
        labels,
        dispatch_run_id
      ) do
    if managed?(key),
      do: Policy.in_force(organisation_id, workspace_id, target_id(key, labels, dispatch_run_id)),
      else: {:error, :unmanaged}
  end

  @doc """
  Whether the key's workspace serves a run configuration: the key may fetch one
  (`run_configuration.fetch`, which is not found on an instance without the `security`
  feature) and `Apiary.Policy.managed?/1` holds for its workspace.
  """
  @spec managed?(AccessKey.t()) :: boolean
  def managed?(%AccessKey{workspace_id: workspace_id} = key) do
    # A verified key carries its workspace; one that does not is given it here.
    key = Repo.preload(key, :workspace)

    Access.can?(Scope.for_access_key(key), :"run_configuration.fetch", key.workspace) and
      Policy.managed_workspace?(workspace_id)
  end

  @doc """
  The digest in force for a run of the key's managed workspace (the caller has asked
  `managed?/1`), or nil when it cannot be read: the answer then carries no such header,
  which means nothing to the gateway. `run` is the run's
  row or nil (a pruned run is looked up by the batch's subject).

  For a run of a workspace's queue, the target is the one the projector gives it
  (`Apiary.Runs.Target.dispatched_id/2`), the baseline's for none. For a run that
  registered (`Apiary.Runs.Registration`), the target is the one its registration's
  labels name, the baseline's when they name none, whatever its events say. For any other
  run, the target is the one the run's row has; else the one the batch's `run.started`
  names; else the digest the request reported, when it is in force, or the baseline's.
  """
  @spec digest_for(AccessKey.t(), Run.t() | nil, Batch.t(), String.t() | nil) :: String.t() | nil
  def digest_for(%AccessKey{} = access_key, run, %Batch{} = batch, reported) do
    %AccessKey{organisation_id: organisation_id, workspace_id: workspace_id} = access_key
    run = run || stored_run(workspace_id, batch)

    with nil <- known_target(run),
         nil <- started_target(access_key, batch),
         true <- is_binary(reported) and Regex.match?(@digest, reported),
         true <- in_force?(workspace_id, reported, run) do
      reported
    else
      target_id when is_binary(target_id) ->
        digest(organisation_id, workspace_id, target_id, run)

      {:dispatched, target_id} ->
        digest(organisation_id, workspace_id, target_id, run)

      {:registered, labels} ->
        digest(organisation_id, workspace_id, target_id(access_key, labels, nil), run)

      _unknown ->
        digest(organisation_id, workspace_id, nil, run)
    end
  rescue
    _exception -> nil
  end

  # The digest of what the run is answered on a reload: the configuration in force,
  # composed for the run with the image it was given and whether it builds its
  # environment image (`Apiary.Policy.ComposedConfiguration`), computed and never stored
  # here.
  defp digest(organisation_id, workspace_id, target_id, run) do
    case Policy.in_force(organisation_id, workspace_id, target_id) do
      {:ok, %RunConfiguration{} = configuration} ->
        ComposedConfiguration.run_digest(configuration, run)

      {:error, _reason} ->
        nil
    end
  end

  # A run the batch names whose row the caller does not hold (a pruned run is looked up
  # by the batch's subject), with what the digest is decided by; nil when there is none.
  defp stored_run(workspace_id, %Batch{subject: subject}) do
    Repo.one(
      from r in Run,
        where: r.workspace_id == ^workspace_id and r.node_run_id == ^subject,
        select:
          struct(r, [
            :target_id,
            :registration_labels,
            :configured_image,
            :started_image_from,
            :started_image,
            :dispatch_run_id,
            :registration_variables,
            :provider_connection_id,
            :id,
            :public_id,
            :organisation_id,
            :workspace_id,
            :node_run_id,
            :run_key_payload,
            :run_code_sha256,
            :run_documents
          ]),
        preload: [:model_keys]
    )
  end

  # For a run of a workspace's queue, its target as the projector reads it; for a run that
  # registered, its registration's labels, which name its target whatever its events say;
  # for any other, the target the run's row has.
  defp known_target(%Run{dispatch_run_id: id, workspace_id: workspace_id}) when is_binary(id),
    do: {:dispatched, Target.dispatched_id(workspace_id, id)}

  defp known_target(%Run{registration_labels: %{} = labels}), do: {:registered, labels}
  defp known_target(%Run{target_id: target_id}) when is_binary(target_id), do: target_id
  defp known_target(_run), do: nil

  defp started_target(access_key, %Batch{events: events}) do
    with %{data: %{"labels" => labels}} <- Enum.find(events, &(&1.type == @started)) do
      target_id(access_key, labels, nil)
    else
      _ -> nil
    end
  end

  # Whether the digest is what the run would be answered under the newest version of the
  # baseline or of any target: that version's digest where nothing is composed for the
  # run, else the digest of the document composed for it
  # (`Apiary.Policy.ComposedConfiguration.run_digest/2`). The versions read are those
  # stored under the digest and those a document with that digest was composed from.
  defp in_force?(workspace_id, digest, run) do
    workspace_id
    |> newest(digest)
    |> Repo.all()
    |> Enum.any?(&(ComposedConfiguration.run_digest(&1, run) == digest))
  end

  defp newest(workspace_id, digest) do
    composed =
      from k in ComposedConfiguration,
        where: k.workspace_id == ^workspace_id and k.digest == ^digest,
        where: not is_nil(k.run_configuration_id),
        select: k.run_configuration_id

    from c in RunConfiguration,
      as: :configuration,
      where: c.workspace_id == ^workspace_id,
      where: c.digest == ^digest or c.id in subquery(composed),
      where:
        not exists(
          from n in RunConfiguration,
            where:
              n.workspace_id == parent_as(:configuration).workspace_id and
                n.version > parent_as(:configuration).version and
                fragment(
                  "? IS NOT DISTINCT FROM ?",
                  n.target_id,
                  parent_as(:configuration).target_id
                )
        )
  end

  # A run of a workspace's queue has its work item's or its collection's target, by
  # adapter and collection ref, as the projector keys it (`Apiary.Runs.Target`), so two
  # collections at one address, or a collection that moved, keep their targets apart.
  # For a run outside the queue, the labels name an address only by the workspace's
  # domain, the rule the projector follows too (`Apiary.Runs.Fold`), and the target is
  # the one target at that address (`Apiary.Runs.Target.id_at/3`): the wire and the
  # projector pick the same, or none.
  # The key's workspace is loaded with it (`Apiary.AccessKeys.fetch_for_verification/1`):
  # a key without it is a caller's mistake, not a reason to read the default domain.
  defp target_id(%AccessKey{workspace_id: workspace_id}, _labels, dispatch_run_id)
       when is_binary(dispatch_run_id),
       do: Target.dispatched_id(workspace_id, dispatch_run_id)

  defp target_id(
         %AccessKey{workspace: %Workspace{} = workspace, workspace_id: workspace_id},
         labels,
         nil
       ) do
    case Domain.target(workspace, labels) do
      {:ok, %{system: system, path: path}} -> Target.id_at(workspace_id, system, path)
      :none -> nil
    end
  end
end

defmodule Apiary.Runs.StartRefusal do
  # What a run's gateway refused at the start, for the codes whose lines name more than
  # the code (`dev.qory.run.refused`, `Apiary.Stages.StopCause`): a run of the queue that
  # ended `run_refused` with `wall_required`, `internal` or `credential_conflict`.
  #
  # `credential_conflict` names the credentials of the run configuration that claim one
  # host together. Each is read back as the person knows it, from the rows the claim wrote
  # for the registered run that was refused: `secret-N` as its secret's name
  # (`Apiary.Runs.RunSecrets`), a model key's credential as the Model keys page names the
  # key (`Apiary.Runs.ModelKey`, `Apiary.ModelKeys.Identity.name_for_value_id/2`), and a work, push or harness entry as the title of the
  # integration it came through (`Apiary.Runs.RunCredential`). Two names of which one is a
  # secret are a conflict the lines can say; any other pair is not.

  @moduledoc false

  import Ecto.Query

  alias Apiary.Connections.Connection
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.ModelKeys.Identity
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.Runs.{Event, ModelKey, Run, RunCredential, RunSecrets}

  @refused "dev.qory.run.refused"

  # The codes of a check of the run's settings on the machine.
  @settings_checks ~w(run_configuration_invalid tool_unknown image_unknown image_not_allowed
                      image_user_root variable_reserved placeholder_conflict
                      mount_mode_conflict mount_contains_forager_files)

  # The codes whose cause a person fixes: a setting, a key, a pool with a wall, or two
  # credentials for one host, also where the lines cannot name the two.
  @person_fixes ["model_key_missing", "wall_required", "credential_conflict" | @settings_checks]

  @typedoc """
  A credential of a conflict: `{:secret, name}`, `{:model_key, name}` or
  `{:integration, title}`.
  """
  @type credential :: {:secret | :model_key | :integration, String.t()}

  @type t ::
          :wall_required
          | :internal
          | {:credential_conflict, credential, credential}
          | nil

  @doc """
  settings_checks/0 is the refusal codes of a check of the run's settings on the machine.
  """
  @spec settings_checks() :: [String.t()]
  def settings_checks, do: @settings_checks

  @doc """
  person_fixes?/1 is whether a person fixes what the refusal `code` is about. Any other
  code, nil too, is a fault in Qory.
  """
  @spec person_fixes?(String.t() | nil) :: boolean
  def person_fixes?(code), do: code in @person_fixes

  @doc """
  of/1 is the refusal of `dispatch_run` that its lines name: `:wall_required`,
  `:internal`, or `{:credential_conflict, first, second}` with a secret first; nil for
  any other run, and for a conflict whose credentials are not two that the lines can
  say.
  """
  @spec of(DispatchRun.t() | map) :: t
  def of(%DispatchRun{end_cause: :run_refused, end_detail: "wall_required"}), do: :wall_required
  def of(%DispatchRun{end_cause: :run_refused, end_detail: "internal"}), do: :internal

  def of(%DispatchRun{id: id, end_cause: :run_refused, end_detail: "credential_conflict"})
      when is_binary(id) do
    case refused(id) do
      {run_id, names} -> conflict(run_id, names)
      nil -> nil
    end
  end

  def of(_dispatch_run), do: nil

  # The registered run of `dispatch_run_id` that was refused last, and the names of its
  # refusal.
  defp refused(dispatch_run_id) do
    Repo.one(
      from e in Event,
        join: r in Run,
        on: r.id == e.run_id,
        where: r.dispatch_run_id == ^dispatch_run_id and e.type == @refused,
        order_by: [desc: e.received_at, desc: e.id],
        limit: 1,
        select: {r.id, e.data}
    )
    |> case do
      {run_id, %{"names" => names}} when is_list(names) ->
        {run_id, Enum.filter(names, &is_binary/1)}

      _none ->
        nil
    end
  end

  defp conflict(run_id, [_first, _second | _rest] = names) do
    shown = Enum.map(names, &credential(run_id, &1))

    case Enum.split_with(shown, &match?({:secret, _name}, &1)) do
      {[first, second | _rest], _others} ->
        {:credential_conflict, first, second}

      {[secret], [{kind, _name} = other | _rest]} when kind != :unknown ->
        {:credential_conflict, secret, other}

      _other ->
        nil
    end
  end

  defp conflict(_run_id, _names), do: nil

  defp credential(run_id, "secret-" <> _rest = name) do
    case Repo.one(
           from s in RunSecrets,
             where: s.run_id == ^run_id and s.name == ^name and s.kind == :credential,
             select: s.placeholder
         ) do
      placeholder when is_binary(placeholder) -> {:secret, placeholder}
      nil -> {:unknown, name}
    end
  end

  defp credential(run_id, name) do
    model_key(run_id, name) || integration(run_id, name) || {:unknown, name}
  end

  defp model_key(run_id, name) do
    Repo.one(
      from k in ModelKey,
        left_join: v in Apiary.Secrets.Value,
        on: v.id == k.secret_value_id,
        left_join: c in assoc(k, :connection),
        where: k.run_id == ^run_id and k.name == ^name,
        select: {v.value_id, c}
    )
    |> case do
      {value_id, %Connection{} = provider} when is_binary(value_id) ->
        {:model_key, Identity.name_for_value_id(provider, value_id)}

      {nil, %Connection{name: provider}} ->
        {:model_key, provider}

      _none ->
        nil
    end
  end

  defp integration(run_id, name) do
    case Repo.one(
           from c in RunCredential,
             join: a in Node,
             on: a.id == c.adapter_id,
             where: c.run_id == ^run_id and c.name == ^name,
             limit: 1,
             select: a
         ) do
      %Node{} = adapter -> {:integration, Apiary.Adapters.title(adapter)}
      nil -> nil
    end
  end
end

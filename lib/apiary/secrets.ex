defmodule Apiary.Secrets do
  @moduledoc """
  Stored secrets, of an organisation, a workspace or a target: values kept by name,
  encrypted at rest, and never shown again once saved. A run receives the secrets in force
  for its target (`run_secrets`): a secret with hosts goes to the run's gateway,
  sealed, which sets it on requests to those hosts, and a secret without hosts goes to the
  run's sessions, sealed, under its name. A model provider's keys go to the gateway alone.
  A run's variables are `Apiary.Variables`.

  A secret (`Apiary.Secrets.Secret`) has a name, unique in the workspace whatever its
  case, a public id (`sec_…`), a note on what it is used for, and either one value or
  several values, each with a **value id** the person names: `GITHUB_APP_PRIVATE_KEY` with
  the values `main-app` and `bot-app`. A secret has at least one value. Adding a second
  value to a secret whose one value has no value id names that value too.

  ## Write-only

  No function of this module returns a value, but `reveal_for_sealing/3`,
  `reveal_run_secret/2` and the reveals
  of a model provider's key, by its value id or its row id, which the secrets endpoint calls
  to seal a value to the gateway (a model key through `Apiary.ModelKeys.reveal_for_sealing/4`),
  and only that. A listing loads the
  values without their ciphertext. Nothing logs a value, and an audit entry names a
  secret and a value id, never a value. A model provider's API key also has a **hint**,
  the last 4 characters of a value of at least 12 characters (none when they hold a
  control character, a format character or a line or paragraph separator), kept beside
  the ciphertext so that a page and an audit entry can tell one key from another
  (`Apiary.Secrets.Value.hint/1`, `Apiary.ModelKeys.Identity`).

  ## At rest

  Each value is encrypted with AES-256-GCM under the **data key** of its workspace, or of
  its organisation for an organisation's secret, with a fresh nonce, and with associated
  data that binds it to that workspace or organisation, its secret's public id and its value
  id (`Apiary.Secrets.Cipher`). The data key, 32 random bytes, is kept only wrapped under
  the instance's values key, which is derived from `APIARY_ENCRYPTION_SECRET`
  (`Apiary.KeyDerivation`), with the values key's id beside it (`Apiary.Secrets.DataKey`).
  Renaming a value id encrypts the value again under the new id. Losing
  `APIARY_ENCRYPTION_SECRET` loses every stored value.

  ## Who, and the trail

  Reading the secrets, their names, notes and value ids, is `secret.read`, every member;
  every change is `secret.write`, owners and admins, asked of the workspace for a new
  secret and of the secret for a change to it. Linking a secret to what uses it is
  `secret.use`. Every change leaves one `secret.write`
  entry in the audit trail, in its transaction, the secret its subject, with
  `details.change` saying what: `created`, `updated`, `value_set`, `value_added`,
  `value_renamed`, `value_deleted` or `deleted`, and the names and value ids it touched.
  A change of a secret's hosts is an `updated` entry, with the hosts as they were and as
  they are, never a value.

  A write locks the scope's organisation `FOR SHARE`, then the workspace, then reads the
  membership again (`Apiary.Access.reload/2`), the security policy's lock order
  (docs/access.md), and a change to a secret locks the secret's row: two writes to one
  secret, or a write and a deletion, take turns.

  A secret in use is not deleted, nor a value in use deleted or given another value id:
  `Apiary.Secrets.Usage` answers.

  ## Hosts

  With the features `factory` and `secrets`, a secret of any level with one value and no
  value id may have hosts (`Apiary.Secrets.PackageSource`): its hosts, its paths and how
  the value is set, and whether the value is also set on the reads of a run's steps.
  `create_secret/3`, `create_organisation_secret/2` and `update_secret/3` take a
  `package_source` with the rest, and `mark_package_source/3` and
  `unmark_package_source/2` change it alone. A run that receives the secret gives its
  gateway one credential for it (`run_secrets`). A secret with hosts takes no
  second value and no value id (`:package_source`). A model provider's keys never have
  hosts.

  ## A target's secrets

  A workspace's secret may belong to one of its targets: its `target_id` is set.
  `list_secrets/2`, `get_secret/3` and `create_secret/3` take the target as their holder;
  the changes of a secret, from `update_secret/3` to `delete_secret/2`, take it as they
  take a workspace's. A target's secret's name is unique among the target's secrets
  whatever its case, and may be a name of the workspace's. Its values are encrypted as a
  workspace's are, under the workspace's data key, with the same associated data.

  ## An organisation's secrets

  A secret may belong to an organisation instead of a workspace: its `workspace_id` is
  nil. `list_organisation_secrets/1`, `get_organisation_secret/2` and
  `create_organisation_secret/2` read and make them; the changes of a secret, from
  `update_secret/3` to `delete_secret/2`, take either, and change a secret only at the
  level it is at, read again there. An organisation's secret's name is unique among the
  organisation's secrets whatever its case, and a workspace's secret may have the same
  name.

  ## One name across the levels

  A secret's name and a variable's are one name (`Apiary.Variables.Resolution`,
  `chain_names/2`): a lower level's secret or variable overrides a higher level's of the
  same name, whichever kind each is, and a level above may lock the name. An
  organisation's or a workspace's secret is locked as a variable is (`lock_secret/2`,
  `unlock_secret/2`); a target's is not. A save of a workspace's or a target's secret
  whose name a level above locks, as a secret or as a variable, is refused on `name`, as
  a variable's is (`Apiary.Variables.locked_above?/3`). A model provider's keys are no
  name of the chain.

  Who may read, change or link them the edition answers
  (`c:Apiary.Edition.organisation_secrets/2`), asked once the membership is read again,
  before anything of them is read or written; whether they may be sealed it answers for
  `:seal`, asked with a nil scope. Its refusal is handed back as it is. Without an edition that
  grants organisation secrets, an organisation's secrets cannot be listed, read, changed
  or sealed.

  A model provider's keys are the values of a secret that the provider links
  (`Apiary.Connections`), in both editions: a secret of the organisation, for a provider
  added for every workspace, or a secret of one workspace, for a provider added for that
  workspace alone. `create_provider_keys/3` makes that secret when the provider is added,
  and `delete_provider_keys/3` deletes it with the provider. Such a secret is entered and
  shown only through its provider: the lists and reads of the organisation's secrets and
  of a workspace's leave it out, `list_provider_keys/2` lists it with its provider, and a
  write to it is not found, unless `Apiary.Connections` writes it as the keys of the
  provider that links it (`provider: provider` on `set_value/5`, `add_value/4`,
  `rename_value/5` and `delete_value/4`). That write asks `Apiary.Access` for
  `provider.write` on the organisation, with the `factory` feature shown to the scope,
  instead of the edition or `secret.write`, and leaves no `secret.write` entry: the
  provider's `provider.write` entry records it.

  Their values are encrypted under the organisation's data key
  (`Apiary.Secrets.OrganisationDataKey`), one per organisation, made with its first
  secret, with associated data that binds each to its organisation, its secret's public
  id and its value id (`Apiary.Secrets.Cipher`, v2). Every change leaves its
  `secret.write` entry in the organisation's trail, with `details.level` `organisation`.

  A write of an organisation's secrets locks the organisation `FOR SHARE`, reads the
  membership again under `FOR SHARE`, asks the edition, then takes the organisation's
  advisory transaction lock for its secrets, so the writes of one organisation's secrets
  take turns and its first secret makes its data key alone; a change to a secret then
  locks the secret's row (docs/access.md).
  """

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, warn: false

  require Logger

  alias Apiary.{Access, Audit, Edition, Features, KeyDerivation, LogMetadata, PublicId, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Connections.Connection
  alias Apiary.Runs.Target
  alias Apiary.ModelKeys.{Group, Login}
  alias Apiary.Secrets.{Cipher, DataKey, OrganisationDataKey, PackageSource, Secret, Usage}
  alias Apiary.Secrets.Value
  alias Apiary.Variables.Denied

  @max_values 32

  @typedoc """
  Why a change is refused: the reasons of `Apiary.Access`, a changeset with what is wrong
  with the input, the uses of a secret or a value in use, the last value of a secret,
  which goes only with the secret, a secret that already has `max_values/0` values, a
  second value or a value id for a secret with hosts, or a data key the
  instance cannot unwrap, because `APIARY_ENCRYPTION_SECRET` is not the one it was
  wrapped under.
  """
  @type refusal ::
          Access.reason()
          | Ecto.Changeset.t()
          | {:in_use, [Usage.use()]}
          | :last_value
          | :too_many_values
          | :package_source
          | :key_unavailable

  @doc "The most values a secret has."
  @spec max_values() :: pos_integer
  def max_values, do: @max_values

  ## Reading

  @doc """
  list_secrets/2 is the secrets `holder` has: the scope's workspace's (`:workspace`), but
  the keys of its model providers, or a target's of the workspace, by name whatever its
  case, each with its values, their value ids and when they were set, never their
  ciphertext, and with its hosts, nil for none: `{:ok, secrets}`, for a reader
  who may `secret.read`; else `{:error, reason}`, `:not_found` where the `secrets` feature
  is off or for a target the workspace does not have.
  """
  @spec list_secrets(Scope.t(), :workspace | Target.t()) ::
          {:ok, [Secret.t()]} | {:error, Access.reason()}
  def list_secrets(%Scope{} = scope, holder \\ :workspace) do
    with :ok <- may_read(scope),
         {:ok, target} <- target(scope, holder) do
      {:ok,
       Repo.all(
         from s in shown_secrets(scope, target),
           order_by: [asc: fragment("lower(?)", s.name), asc: s.id],
           preload: [:package_source, values: ^values_query()]
       )}
    end
  end

  @doc """
  get_secret/3 is the secret with the public id `public_id` that `holder` has, the scope's
  workspace (`:workspace`) or one of its targets, with its values as `list_secrets/2`
  loads them: `{:ok, secret}`, for a reader who may `secret.read`; else
  `{:error, reason}`, `:not_found` for a secret the holder does not have, or the keys of
  a model provider.
  """
  @spec get_secret(Scope.t(), term, :workspace | Target.t()) ::
          {:ok, Secret.t()} | {:error, Access.reason()}
  def get_secret(%Scope{} = scope, public_id, holder \\ :workspace) do
    with :ok <- may_read(scope),
         {:ok, target} <- target(scope, holder),
         true <- PublicId.valid?("sec", public_id),
         %Secret{} = secret <-
           Repo.one(
             from s in shown_secrets(scope, target),
               where: s.public_id == ^public_id,
               preload: [:package_source, values: ^values_query()]
           ) do
      {:ok, secret}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  list_organisation_secrets/1 is the scope's organisation's secrets, those without a
  workspace, but the keys of its model providers, by name whatever its case, each with its values, their value ids and when
  they were set, never their ciphertext, as `list_secrets/2` loads them: `{:ok, secrets}`,
  where the edition lets the scope's person read them
  (`c:Apiary.Edition.organisation_secrets/2`, `:read`); else its `{:error, reason}`.
  """
  @spec list_organisation_secrets(Scope.t()) ::
          {:ok, [Secret.t()]} | {:error, Access.reason()}
  def list_organisation_secrets(%Scope{} = scope) do
    with :ok <- may_read_organisation(scope) do
      {:ok,
       Repo.all(
         from s in shown_organisation_secrets(scope),
           order_by: [asc: fragment("lower(?)", s.name), asc: s.id],
           preload: [:package_source, values: ^values_query()]
       )}
    end
  end

  @doc """
  get_organisation_secret/2 is the scope's organisation's secret, one without a
  workspace, with the public id `public_id`, with its values as `list_secrets/2` loads
  them: `{:ok, secret}`, where the edition lets the scope's person read them; else
  `{:error, reason}`, the edition's, or `:not_found` for a secret the organisation does
  not have at its level, or the keys of a model provider.
  """
  @spec get_organisation_secret(Scope.t(), term) ::
          {:ok, Secret.t()} | {:error, Access.reason()}
  def get_organisation_secret(%Scope{} = scope, public_id) do
    with :ok <- may_read_organisation(scope),
         true <- PublicId.valid?("sec", public_id),
         %Secret{} = secret <-
           Repo.one(
             from s in shown_organisation_secrets(scope),
               where: s.public_id == ^public_id,
               preload: [:package_source, values: ^values_query()]
           ) do
      {:ok, secret}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  list_uses/2 is what uses each of `secrets`, as `list_secrets/2` or
  `list_organisation_secrets/1` gave them (`Apiary.Secrets.Usage`), by the secret's row
  id: `{:ok, uses}`, for a reader who may read every level among them, `secret.read` for
  the scope's workspace's, and the edition's answer for the organisation's; else
  `{:error, reason}`. A secret of another workspace or organisation, or the keys of a
  model provider kept as the organisation's secret, is used by nothing here. The keys of a
  model provider kept as the workspace's secret are used by that provider and by the
  model choices that chose one of them.
  """
  @spec list_uses(Scope.t(), [Secret.t()]) ::
          {:ok, %{Ecto.UUID.t() => [Usage.use()]}} | {:error, Access.reason()}
  def list_uses(%Scope{} = scope, secrets) when is_list(secrets) do
    {at_organisation, at_workspace} = Enum.split_with(secrets, &is_nil(&1.workspace_id))

    with :ok <- may_read_uses(scope, at_organisation, at_workspace) do
      {:ok, Map.new(secrets, &{&1.id, uses_in(scope, &1)})}
    end
  end

  # A list of none, or with a workspace's secret, is asked of the workspace (`secret.read`);
  # one with an organisation's secret, of the edition; one with both, of both.
  defp may_read_uses(scope, [], _at_workspace), do: may_read(scope)
  defp may_read_uses(scope, _at_organisation, []), do: may_read_organisation(scope)

  defp may_read_uses(scope, _at_organisation, _at_workspace) do
    with :ok <- may_read(scope), do: may_read_organisation(scope)
  end

  defp uses_in(
         %Scope{organisation: %Organisation{id: organisation_id}},
         %Secret{id: id, organisation_id: organisation_id, workspace_id: nil} = secret
       ) do
    if Usage.provider_keys?(id), do: [], else: Usage.uses(Repo, secret)
  end

  defp uses_in(
         %Scope{workspace: %Workspace{id: workspace_id}},
         %Secret{workspace_id: workspace_id} = secret
       )
       when not is_nil(workspace_id),
       do: Usage.uses(Repo, secret)

  defp uses_in(_scope, %Secret{}), do: []

  defp may_read(%Scope{workspace: %Workspace{} = workspace} = scope),
    do: Access.authorize(scope, :"secret.read", workspace)

  defp may_read(_scope), do: {:error, :not_found}

  # The edition's answer for the organisation's secrets, asked of the membership as it is
  # now (`Access.reload/2`).
  defp may_read_organisation(%Scope{organisation: %Organisation{}} = scope),
    do: scope |> Access.reload() |> organisation_verdict(:read)

  defp may_read_organisation(_scope), do: {:error, :not_found}

  defp organisation_verdict(%Scope{organisation: %Organisation{}} = scope, verb),
    do: Edition.organisation_secrets(scope, verb)

  defp organisation_verdict(_scope, _verb), do: {:error, :not_found}

  @doc """
  change_secret/2 is the changeset of a secret's name and note, for a form, without any
  `value` among its params.
  """
  @spec change_secret(Secret.t(), map) :: Ecto.Changeset.t()
  def change_secret(%Secret{} = secret, attrs \\ %{}),
    do: secret |> Secret.changeset(attrs) |> scrub()

  defp secrets(%Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{id: workspace_id}
       }) do
    from s in Secret,
      where: s.organisation_id == ^organisation_id and s.workspace_id == ^workspace_id
  end

  # The scope's organisation's secrets, those without a workspace.
  defp organisation_secrets(%Scope{organisation: %Organisation{id: organisation_id}}) do
    from s in Secret,
      where: s.organisation_id == ^organisation_id and is_nil(s.workspace_id)
  end

  # The same, but the keys of its model providers, which only `Apiary.Connections` and
  # `list_provider_keys/2` read.
  defp shown_organisation_secrets(%Scope{} = scope),
    do: scope |> organisation_secrets() |> without_provider_keys(scope)

  # The secrets of the scope's workspace (nil) or of one of its targets, but the keys of
  # its model providers.
  defp shown_secrets(%Scope{} = scope, target),
    do: scope |> secrets() |> at_target(target) |> without_provider_keys(scope)

  defp at_target(query, nil), do: where(query, [s], is_nil(s.target_id))
  defp at_target(query, %Target{id: id}), do: where(query, [s], s.target_id == ^id)

  defp without_provider_keys(query, %Scope{organisation: %Organisation{id: organisation_id}}) do
    from s in query,
      where:
        s.id not in subquery(
          from c in Connection,
            where: c.organisation_id == ^organisation_id and not is_nil(c.secret_id),
            select: c.secret_id
        )
  end

  @typedoc """
  A model provider's keys as `list_provider_keys/2` lists them: the secret, with its
  values as `list_secrets/2` loads them, never their ciphertext; the provider that links
  it; and the value ids of its values, in their order.
  """
  @type provider_keys :: %{
          secret: Secret.t(),
          provider: Connection.t(),
          value_ids: [String.t()]
        }

  @doc """
  list_provider_keys/2 is the secrets whose values are the keys of the scope's
  organisation's model providers, at one level: `:workspace`, the secrets of the scope's
  workspace, the keys of the providers added for that workspace alone; or
  `:organisation`, the organisation's secrets, the keys of the providers added for every
  workspace. Each is a `t:provider_keys/0`, by the provider's name whatever its case,
  never a value. Only the providers of the organisation's chain are listed.

  `{:ok, keys}` where the features `factory` and `secrets` are shown to the scope, for a
  reader who may `secret.read` on the scope's workspace (`:workspace`) or
  `connection.read` on the organisation (`:organisation`), as the providers are read
  (`Apiary.Connections.list_providers/2`); else `{:error, reason}`, `:not_found` with
  either feature off or a scope without a workspace for `:workspace`.
  """
  @spec list_provider_keys(Scope.t(), :workspace | :organisation) ::
          {:ok, [provider_keys]} | {:error, Access.reason()}
  def list_provider_keys(%Scope{} = scope, level) when level in [:workspace, :organisation] do
    with :ok <- keys_shown(scope),
         :ok <- may_read_keys(scope, level) do
      %Scope{organisation: %Organisation{id: organisation_id}} = scope

      secrets = if level == :workspace, do: secrets(scope), else: organisation_secrets(scope)

      rows =
        Repo.all(
          from s in secrets,
            join: c in Connection,
            on: c.secret_id == s.id and c.organisation_id == s.organisation_id,
            where:
              c.organisation_id == ^organisation_id and not is_nil(c.provider_kind) and
                c.chain == "organisation",
            order_by: [asc: fragment("lower(?)", c.name), asc: c.id],
            select: {s, c}
        )

      secrets = Repo.preload(Enum.map(rows, &elem(&1, 0)), values: values_query())

      {:ok,
       Enum.zip_with(secrets, rows, fn secret, {_secret, provider} ->
         %{secret: secret, provider: provider, value_ids: Enum.map(secret.values, & &1.value_id)}
       end)}
    end
  end

  defp keys_shown(scope) do
    if Features.visible?(scope, :factory) and Features.visible?(scope, :secrets),
      do: :ok,
      else: {:error, :not_found}
  end

  defp may_read_keys(scope, :workspace), do: may_read(scope)

  defp may_read_keys(%Scope{organisation: %Organisation{} = organisation} = scope, :organisation),
    do: Access.authorize(scope, :"connection.read", organisation)

  defp may_read_keys(_scope, :organisation), do: {:error, :not_found}

  defp values_query do
    from v in Value, select: struct(v, ^Value.public_fields()), order_by: [asc: v.value_id]
  end

  @doc """
  chain_names/2 is the names of the stored secrets in the chains of `workspace_id`, of the
  organisation `organisation_id`, by level, as `Apiary.Variables.Resolution.resolve/1`
  takes a level's secrets: each `%{name: name, locked: locked, secret: true}`. The
  organisation's (`organisation`) only where the edition seals them
  (`c:Apiary.Edition.organisation_secrets/2`, `:seal`), the workspace's (`workspace`),
  and each target's (`targets`, by the target's id); never a model provider's keys. One
  query, which reads no value. It asks nothing of `Apiary.Access`: its callers have.
  """
  @spec chain_names(Ecto.UUID.t(), Ecto.UUID.t()) :: %{
          organisation: [map],
          workspace: [map],
          targets: %{Ecto.UUID.t() => [map]}
        }
  def chain_names(organisation_id, workspace_id)
      when is_binary(organisation_id) and is_binary(workspace_id) do
    organisation? = Edition.organisation_secrets(nil, :seal) == :ok

    rows =
      Repo.all(
        from s in Secret,
          where:
            s.organisation_id == ^organisation_id and
              (s.workspace_id == ^workspace_id or
                 (^organisation? and is_nil(s.workspace_id))),
          where:
            s.id not in subquery(
              from c in Connection,
                where: c.organisation_id == ^organisation_id and not is_nil(c.secret_id),
                select: c.secret_id
            ),
          order_by: [asc: fragment("lower(?)", s.name), asc: s.id],
          select: {s.workspace_id, s.target_id, s.name, s.locked}
      )

    Enum.reduce(rows, %{organisation: [], workspace: [], targets: %{}}, fn
      {nil, _target_id, name, locked}, acc ->
        Map.update!(acc, :organisation, &(&1 ++ [item(name, locked)]))

      {_workspace_id, nil, name, locked}, acc ->
        Map.update!(acc, :workspace, &(&1 ++ [item(name, locked)]))

      {_workspace_id, target_id, name, locked}, acc ->
        update_in(
          acc.targets,
          &Map.update(&1, target_id, [item(name, locked)], fn items ->
            items ++ [item(name, locked)]
          end)
        )
    end)
  end

  defp item(name, locked), do: %{name: name, locked: locked, secret: true}

  ## Writing

  @doc """
  create_secret/3 stores a new secret of `holder`, the scope's workspace (`:workspace`) or
  one of its targets (`secret.write`), with its values, in one transaction. `attrs` has `name`, `note` (optional), and either

  - `value`, and `value_id`, optional: a secret of one value; or
  - `values`, a list of maps, each with `value_id`, required, and `value`, or a map of
    them by index, as a form sends them, taken in the order of the index: a secret of
    several values, at most `max_values/0`, each value id unique in the secret. A
    `value` or `value_id` beside them is not looked at.

  With `package_source`, a map of `hosts`, `paths`, `scheme`, `username` or `header`, and
  `reads_only` (`Apiary.Secrets.PackageSource.changeset/2`), the secret gets those hosts
  in the same transaction: only a secret of one value without a value id, with the
  features `factory` and `secrets` shown to the scope, else `:not_found`.

  `{:ok, secret}`, its values loaded without their ciphertext; or `{:error, refusal}`, a
  changeset whose errors are on `name`, `note`, `value` or `value_id`, on `hosts`, `paths`,
  `scheme`, `username`, `header` or `package_source` for its hosts, or, for several
  values, on `values` and on each value's changeset. More than `max_values/0` values
  are refused with an error on `values` before any of them is looked at, and none is
  under it. Otherwise, several values refused by their checks or by the secret's name
  have their changesets under `values`, in the order they came, each with its errors on
  its `value_id` and its `value`; no value at all is an error on `values`. A
  value ID or a value that is not text is invalid. The changeset holds no value, nor do
  the changesets of the values under it.
  """
  @spec create_secret(Scope.t(), map, :workspace | Target.t()) ::
          {:ok, Secret.t()} | {:error, refusal}
  def create_secret(%Scope{} = scope, attrs, holder \\ :workspace) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    write(scope, fn scope, workspace ->
      with {:ok, target} <- target(scope, holder) do
        new_secret(
          scope,
          %Secret{
            organisation_id: workspace.organisation_id,
            workspace_id: workspace.id,
            target_id: target && target.id
          },
          attrs,
          Access.check(scope, :"secret.write", target || workspace)
        )
      end
    end)
    |> reload()
  end

  @doc """
  create_organisation_secret/2 stores a new secret of the scope's organisation, without a
  workspace, with its values, in one transaction, where the edition lets the scope's
  person change the organisation's secrets (`c:Apiary.Edition.organisation_secrets/2`,
  `:write`). `attrs` and the answer are `create_secret/3`'s; a refusal of the edition is
  its `{:error, reason}`, as it is.
  """
  @spec create_organisation_secret(Scope.t(), map) :: {:ok, Secret.t()} | {:error, refusal}
  def create_organisation_secret(%Scope{} = scope, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    write_organisation(scope, :release, fn scope, organisation ->
      new_secret(scope, %Secret{organisation_id: organisation.id, workspace_id: nil}, attrs, :ok)
    end)
    |> reload()
  end

  # A new secret at the level `secret` names, with its values, once `may` is `:ok`.
  defp new_secret(scope, %Secret{} = secret, attrs, may, opts \\ []) do
    secret_changeset =
      %{
        secret
        | public_id: PublicId.generate("sec"),
          created_by_id: scope.user.id,
          updated_by_id: scope.user.id
      }
      |> Secret.changeset(attrs)
      |> checked_name(scope, opts)

    {how, value_changesets} = new_values(attrs)
    package = package_change(secret, attrs, unnamed_one?(how, value_changesets))

    with :ok <- may,
         :ok <- may_mark(scope, secret, package),
         :ok <- valid_new(how, secret_changeset, value_changesets, package),
         {:ok, secret} <-
           secret_changeset |> PublicId.Insert.insert() |> with_values(how, value_changesets),
         :ok <- within_limits(secret_changeset, secret, opts),
         {:ok, value_ids} <- insert_values(scope, secret, value_changesets, hint?(opts)),
         {:ok, source} <- write_package_source(secret, nil, package),
         {:ok, _entry} <-
           entry(opts, scope, secret, %{
             after:
               put_if(
                 %{name: secret.name, note: secret.note, value_ids: value_ids},
                 package_summary(source),
                 :package_source
               ),
             details:
               level(secret, %{change: "created", secret_id: secret.public_id, name: secret.name})
           }) do
      {:ok, secret}
    end
  end

  # After the write, in its transaction: a secret is one of the variables and secrets a
  # run takes, so a new one, or a new name, is refused where it would take a holder it
  # reaches over the limit (`Apiary.Variables.secret_limits/1`), on `name`, and the write
  # rolls back. A model provider's keys are no name of the chain.
  defp within_limits(changeset, secret, opts) do
    if opts[:provider] do
      :ok
    else
      case Apiary.Variables.secret_limits(secret) do
        :ok -> :ok
        {message, keys} -> {:error, Ecto.Changeset.add_error(changeset, :name, message, keys)}
      end
    end
  end

  defp renamed_within_limits(changeset, current, updated) do
    if updated.name == current.name,
      do: :ok,
      else: within_limits(changeset, updated, [])
  end

  # Whether a new secret has one value without a value id, as a secret with hosts takes.
  defp unnamed_one?(:one, [%Ecto.Changeset{} = value]),
    do: is_nil(Ecto.Changeset.get_field(value, :value_id))

  defp unnamed_one?(_how, _values), do: false

  # An entry's details, with `level: "organisation"` for a secret of an organisation, and
  # `level: "target"` and its `target_id` for a target's.
  defp level(%Secret{workspace_id: nil}, details), do: Map.put(details, :level, "organisation")

  defp level(%Secret{target_id: target_id}, details) when not is_nil(target_id),
    do: Map.merge(details, %{level: "target", target_id: target_id})

  defp level(%Secret{}, details), do: details

  # A new name that the variables refuse: one a level above locks, as a secret or as a
  # variable; one a variable of the same level sets, compared without case, as a name is
  # one thing whichever kind sets it; or one a variable of the chain spells otherwise
  # (`Apiary.Variables.secret_name_refusal/3`). Refused on `name`, in the variables' words.
  # A model provider's keys are no name of the chain.
  defp checked_name(changeset, scope, opts) do
    name = Ecto.Changeset.get_change(changeset, :name)

    refusal =
      if changeset.valid? and is_binary(name) and is_nil(opts[:provider]),
        do: name_refusal(changeset, scope, name)

    case refusal do
      {message, keys} -> Ecto.Changeset.add_error(changeset, :name, message, keys)
      nil -> changeset
    end
  end

  defp name_refusal(changeset, scope, name) do
    target_id = Ecto.Changeset.get_field(changeset, :target_id)

    case {Ecto.Changeset.get_field(changeset, :workspace_id), scope} do
      {nil, %Scope{organisation: %Organisation{id: organisation_id}}} ->
        organisation_name_refusal(organisation_id, name)

      {workspace_id, %Scope{workspace: %Workspace{id: workspace_id} = workspace}} ->
        if Apiary.Variables.locked_above?(workspace, target_id, name),
          do: {dgettext_noop("errors", "is locked above, so it cannot be set here"), []},
          else: Apiary.Variables.secret_name_refusal(workspace, target_id, name)

      _other ->
        nil
    end
  end

  # An organisation's secret: a variable of the organisation of the name, compared without
  # case, read under the lock its writes take (`write_organisation/3`); or a variable of a
  # workspace or target of the organisation that spells it otherwise.
  defp organisation_name_refusal(organisation_id, name) do
    key = String.downcase(name)

    if Enum.any?(
         Edition.organisation_variable_names(organisation_id),
         &(String.downcase(&1) == key)
       ) do
      {dgettext_noop("errors", "is already set here, compared without case"), []}
    else
      case Repo.one(
             from v in Apiary.Variables.Variable,
               join: w in Workspace,
               on: w.id == v.workspace_id and is_nil(w.deletion_marked_at),
               where: v.organisation_id == ^organisation_id,
               where: fragment("lower(?)", v.name) == ^key and v.name != ^name,
               order_by: [asc: v.name, asc: w.name],
               select: {v.name, w.name},
               limit: 1
           ) do
        {other, workspace} ->
          {dgettext_noop("errors", "is %{name} in %{workspace}: use the same spelling"),
           name: other, workspace: workspace}

        nil ->
          nil
      end
    end
  end

  @doc """
  lock_organisation_names/1 takes the lock every write of the organisation's stored
  secrets takes, held until the transaction ends, and is the names of its secrets, but a
  model provider's keys: for a write of the organisation's variables, which takes it after
  the lock of its variables, as a write of the secrets does
  (`c:Apiary.Edition.lock_organisation_variables/1`).
  """
  @spec lock_organisation_names(Ecto.UUID.t()) :: [String.t()]
  def lock_organisation_names(organisation_id) when is_binary(organisation_id) do
    :ok = lock_organisation_secrets(organisation_id)

    Repo.all(
      from s in Secret,
        where: s.organisation_id == ^organisation_id and is_nil(s.workspace_id),
        where:
          s.id not in subquery(
            from c in Connection,
              where: c.organisation_id == ^organisation_id and not is_nil(c.secret_id),
              select: c.secret_id
          ),
        select: s.name
    )
  end

  # A new secret's values: its one value, its value id optional; or several, each with a
  # value id, unique among them.
  defp new_values(%{"values" => values}) do
    if entries(values) > @max_values,
      do: {:several, :too_many},
      else: {:several, value_changesets(values)}
  end

  defp new_values(attrs), do: {:one, [Value.changeset(%Value{}, attrs)]}

  # How many values were sent, counted before any is looked at.
  defp entries(values) when is_map(values), do: map_size(values)
  defp entries(values) when is_list(values), do: length(values)
  defp entries(_values), do: 0

  defp value_changesets(values) do
    values
    |> in_order()
    |> Enum.map(fn value ->
      value = Map.new(value, fn {key, field} -> {to_string(key), field} end)
      Value.changeset(%Value{}, value, value_id: :required)
    end)
    |> unique_value_ids()
  end

  # A form's values by index ("0", "1", …), in the order of the index; a list as it is.
  defp in_order(values) when is_list(values), do: Enum.filter(values, &is_map/1)

  defp in_order(values) when is_map(values) do
    values
    |> Enum.flat_map(fn {index, value} ->
      case Integer.parse(to_string(index)) do
        {index, ""} when is_map(value) -> [{index, value}]
        _other -> []
      end
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp in_order(_values), do: []

  # A value id taken by a value before it is refused on the later one.
  defp unique_value_ids(changesets) do
    {changesets, _seen} =
      Enum.map_reduce(changesets, MapSet.new(), fn changeset, seen ->
        case Ecto.Changeset.get_field(changeset, :value_id) do
          nil ->
            {changeset, seen}

          value_id ->
            if MapSet.member?(seen, value_id),
              do:
                {Ecto.Changeset.add_error(
                   changeset,
                   :value_id,
                   dgettext_noop("errors", "is already a value ID of this secret")
                 ), seen},
              else: {changeset, MapSet.put(seen, value_id)}
        end
      end)

    changesets
  end

  # A new secret's changesets, all checked before anything is written. For one value, its
  # errors on the secret's changeset, so a form shows every error at once; for several,
  # the values' changesets under the secret's, each with its own, and the count of them
  # on `values`.
  # A new secret's verdict with its hosts': several values refused for the
  # hosts alone keep their changesets under the secret's, as when one of them is
  # refused.
  defp valid_new(how, secret, values, package) do
    case how |> valid_new(secret, values) |> valid_package(secret, package) do
      {:error, %Ecto.Changeset{}} = refused when is_list(values) ->
        with_values(refused, how, values)

      result ->
        result
    end
  end

  defp valid_new(:one, secret, [value]), do: valid(secret, value)

  defp valid_new(:several, secret, :too_many) do
    {:error,
     Ecto.Changeset.add_error(
       secret,
       :values,
       dgettext_noop("errors", "A secret holds at most %{count} values."),
       count: @max_values,
       validation: :length,
       kind: :max
     )}
  end

  defp valid_new(:several, secret, values) do
    count = length(values)

    secret =
      if count == 0,
        do:
          Ecto.Changeset.add_error(secret, :values, dgettext_noop("errors", "can't be blank"),
            validation: :required
          ),
        else: secret

    if secret.valid? and Enum.all?(values, & &1.valid?) do
      :ok
    else
      {:error, %{Ecto.Changeset.put_assoc(secret, :values, values) | valid?: false}}
    end
  end

  # A new secret the database refused, its name taken: for several values, with their
  # changesets under it all the same, so a form shows each as it was.
  defp with_values({:error, %Ecto.Changeset{} = secret}, :several, values),
    do: {:error, %{Ecto.Changeset.put_assoc(secret, :values, values) | valid?: false}}

  defp with_values(result, _how, _values), do: result

  defp insert_values(scope, secret, changesets, hint?) do
    Enum.reduce_while(changesets, {:ok, []}, fn changeset, {:ok, value_ids} ->
      case insert_value(scope, secret, changeset, hint?) do
        {:ok, value} -> {:cont, {:ok, value_ids ++ [value.value_id]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc """
  update_secret/3 changes a secret's name or note (`secret.write`; for an organisation's
  secret, the edition's `:write`): `{:ok, secret}`, or `{:error, refusal}`. A change that
  changes nothing leaves no entry.

  With the key `package_source` among `attrs`, it also sets the secret's hosts in
  the same transaction: to the map there, as `mark_package_source/3` does, or to none for
  nil, as `unmark_package_source/2` does. A refused one puts its errors on the changeset
  with those of the name and the note.
  """
  @spec update_secret(Scope.t(), Secret.t(), map) :: {:ok, Secret.t()} | {:error, refusal}
  def update_secret(%Scope{} = scope, %Secret{} = secret, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    write_secret(scope, secret, [release: true], fn scope, current ->
      changeset =
        current
        |> Secret.changeset(Map.delete(attrs, "package_source"))
        |> Ecto.Changeset.put_change(:updated_by_id, scope.user.id)
        |> checked_name(scope, [])

      package = package_change(current, attrs)

      with :ok <- may_mark(scope, current, package),
           :ok <- valid_package(valid(changeset), changeset, package),
           {:ok, updated} <- updated(scope, current, changeset),
           :ok <- renamed_within_limits(changeset, current, updated) do
        put_package_source(scope, updated, package)
      end
    end)
    |> reload()
  end

  # The name and the note of `current` as `changeset` has them, with the `updated` entry
  # of what changed; nothing written when nothing did.
  defp updated(scope, current, changeset) do
    case Audit.changed(current, Ecto.Changeset.apply_changes(changeset), [:name, :note]) do
      nil ->
        {:ok, current}

      changed ->
        with {:ok, updated} <- Repo.update(changeset),
             {:ok, _entry} <-
               Audit.record(
                 Repo,
                 scope,
                 :"secret.write",
                 updated,
                 Map.put(
                   changed,
                   :details,
                   level(updated, %{
                     change: "updated",
                     secret_id: updated.public_id,
                     name: updated.name
                   })
                 )
               ) do
          {:ok, updated}
        end
    end
  end

  ## Hosts

  @doc """
  mark_package_source/3 gives a secret of any level its hosts, or changes the ones it has
  (`secret.write`, or the edition's `:write` for an organisation's secret, with the
  features `factory` and `secrets` shown to the scope): `attrs` has `hosts`, `paths`,
  `scheme`, `username` or `header`, and `reads_only`
  (`Apiary.Secrets.PackageSource.changeset/2`). `{:ok, secret}`, or `{:error, refusal}`: a
  changeset of the hosts, whose errors are on `hosts`, `paths`, `scheme`, `username` or
  `header`, and on `package_source` for a secret with several values or with a value id;
  `:not_found` for a model provider's keys, or without the features. A run claimed before
  the change keeps the entry it has.
  """
  @spec mark_package_source(Scope.t(), Secret.t(), map) :: {:ok, Secret.t()} | {:error, refusal}
  def mark_package_source(%Scope{} = scope, %Secret{} = secret, attrs) when is_map(attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    package_source(scope, secret, %{"package_source" => attrs})
  end

  @doc """
  unmark_package_source/2 removes a secret's hosts (`secret.write`, with the
  features `factory` and `secrets` shown to the scope): `{:ok, secret}`, also for a secret
  that has none, or `{:error, refusal}`. The secret and its value stay.
  """
  @spec unmark_package_source(Scope.t(), Secret.t()) :: {:ok, Secret.t()} | {:error, refusal}
  def unmark_package_source(%Scope{} = scope, %Secret{} = secret),
    do: package_source(scope, secret, %{"package_source" => nil})

  defp package_source(scope, secret, attrs) do
    write_secret(scope, secret, [], fn scope, current ->
      package = package_change(current, attrs)

      with :ok <- may_mark(scope, current, package),
           :ok <- valid_package(:ok, nil, package) do
        put_package_source(scope, current, package)
      end
    end)
    |> reload()
  end

  # What a write does to a secret's hosts: `:keep` without the key
  # `package_source` among `attrs`, nil to remove it, or the changeset of the one the
  # secret gets. Only a secret of one value without a value id takes one: `one?` says so
  # for a new secret, and the values of `secret` for one that is stored.
  defp package_change(%Secret{} = secret, attrs, one? \\ nil) do
    case Map.fetch(attrs, "package_source") do
      :error ->
        :keep

      {:ok, nil} ->
        nil

      {:ok, fields} ->
        one? = if is_nil(one?), do: match?([%Value{value_id: nil}], secret.values), else: one?

        secret
        |> package_of()
        |> PackageSource.changeset(if(is_map(fields), do: fields, else: %{}))
        |> one_value(one?)
    end
  end

  defp package_of(%Secret{id: id, package_source: %PackageSource{} = source}) when is_binary(id),
    do: source

  defp package_of(%Secret{}), do: %PackageSource{}

  defp one_value(changeset, true), do: changeset

  defp one_value(changeset, false),
    do:
      Ecto.Changeset.add_error(
        changeset,
        :package_source,
        dgettext_noop("errors", "A secret with hosts takes one value. Remove the others.")
      )

  # A secret of any level has hosts where the features `factory` and `secrets` are both
  # shown to the scope.
  defp may_mark(_scope, _secret, :keep), do: :ok
  defp may_mark(scope, %Secret{}, _package), do: keys_shown(scope)

  # `result`, the verdict on the secret's name, note and values, with the errors of a
  # refused hosts: on `secret`, the secret's changeset, so a form shows every
  # error at once, or, where there is none, as the hosts' changeset.
  defp valid_package(result, secret, %Ecto.Changeset{valid?: false} = package) do
    case {result, secret} do
      {:ok, nil} ->
        {:error, package}

      {:ok, %Ecto.Changeset{}} ->
        {:error, %{secret | errors: secret.errors ++ package.errors, valid?: false}}

      {{:error, %Ecto.Changeset{} = refused}, _secret} ->
        {:error, %{refused | errors: refused.errors ++ package.errors}}
    end
  end

  defp valid_package(result, _secret, _package), do: result

  # The hosts of `current` as `package` has it (`package_change/3`), with the
  # `updated` entry of what changed.
  defp put_package_source(_scope, %Secret{} = current, :keep), do: {:ok, current}

  defp put_package_source(scope, %Secret{package_source: before} = current, package) do
    with {:ok, source} <- write_package_source(current, before, package),
         {:ok, _entry} <- package_entry(scope, current, before, source) do
      {:ok, %{current | package_source: source}}
    end
  end

  defp write_package_source(_secret, _before, :keep), do: {:ok, nil}
  defp write_package_source(_secret, nil, nil), do: {:ok, nil}

  defp write_package_source(_secret, %PackageSource{} = before, nil) do
    with {:ok, _deleted} <- Repo.delete(before), do: {:ok, nil}
  end

  defp write_package_source(%Secret{id: id}, _before, %Ecto.Changeset{} = package),
    do: package |> Ecto.Changeset.put_change(:secret_id, id) |> Repo.insert_or_update()

  defp package_entry(scope, %Secret{} = secret, before, source) do
    case {package_summary(before), package_summary(source)} do
      {same, same} ->
        {:ok, nil}

      {was, is} ->
        Audit.record(Repo, scope, :"secret.write", secret, %{
          before: %{package_source: was},
          after: %{package_source: is},
          details:
            level(secret, %{change: "updated", secret_id: secret.public_id, name: secret.name})
        })
    end
  end

  # Hosts as an audit entry has them: where and how the value is set.
  defp package_summary(%PackageSource{} = source),
    do: source |> Map.take(PackageSource.fields()) |> Map.update!(:scheme, &Atom.to_string/1)

  defp package_summary(nil), do: nil

  # A secret with hosts has one value without a value id.
  defp not_package_source(%Secret{package_source: %PackageSource{}}),
    do: {:error, :package_source}

  defp not_package_source(%Secret{}), do: :ok

  @doc """
  set_value/4 replaces a value of a secret (`secret.write`; for an organisation's secret,
  the edition's `:write`): the one named `value_id`, or the secret's one value without a
  value id when `value_id` is nil. `{:ok, secret}`, or `{:error, refusal}`: `:not_found` for
  a value id the secret does not have, a changeset whose error is on `value`.
  """
  @spec set_value(Scope.t(), Secret.t(), String.t() | nil, String.t(), keyword) ::
          {:ok, Secret.t()} | {:error, refusal}
  def set_value(%Scope{} = scope, %Secret{} = secret, value_id, value, opts \\ []) do
    write_secret(scope, secret, opts, fn scope, current ->
      with {:ok, row} <- fetch_value(current, value_id),
           changeset = Value.changeset(row, %{"value" => value}),
           :ok <- valid(changeset),
           {:ok, _row} <-
             encrypt_and_write(scope, current, changeset, :update, hint?(opts)),
           {:ok, current} <- touch(scope, current),
           {:ok, _entry} <-
             entry(opts, scope, current, %{
               details:
                 level(current, %{
                   change: "value_set",
                   secret_id: current.public_id,
                   name: current.name,
                   value_id: value_id
                 })
             }) do
        {:ok, current}
      end
    end)
    |> reload()
  end

  @doc """
  add_value/3 adds a value with its value id to a secret (`secret.write`; for an
  organisation's secret, the edition's `:write`): `attrs` has `value_id` and `value`, and,
  when the secret's one value has no value id yet, `first_value_id`, the value id that value
  takes. `{:ok, secret}`, or `{:error, refusal}`: a changeset whose errors are on `value`,
  `value_id` or `first_value_id`; `:too_many_values` past `max_values/0`;
  `:package_source` for a secret with hosts, which has one value.
  """
  @spec add_value(Scope.t(), Secret.t(), map, keyword) :: {:ok, Secret.t()} | {:error, refusal}
  def add_value(%Scope{} = scope, %Secret{} = secret, attrs, opts \\ []) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    write_secret(scope, secret, opts, fn scope, current ->
      changeset = Value.changeset(%Value{}, attrs, value_id: :required)
      unnamed = Enum.find(current.values, &is_nil(&1.value_id))

      with :ok <- not_package_source(current),
           :ok <- room_for_another(current),
           {:ok, first} <- first_value_id(unnamed, attrs, changeset),
           :ok <- valid(changeset),
           :ok <- rename_first(scope, current, unnamed, first),
           {:ok, _row} <- insert_value(scope, current, changeset, hint?(opts)),
           {:ok, current} <- touch(scope, current),
           {:ok, _entry} <-
             entry(opts, scope, current, %{
               details:
                 %{
                   change: "value_added",
                   secret_id: current.public_id,
                   name: current.name,
                   value_id: Ecto.Changeset.get_field(changeset, :value_id)
                 }
                 |> put_if(first, :first_value_id)
                 |> then(&level(current, &1))
             }) do
        {:ok, current}
      end
    end)
    |> reload()
  end

  defp room_for_another(%Secret{values: values}) when length(values) < @max_values, do: :ok
  defp room_for_another(%Secret{}), do: {:error, :too_many_values}

  # The value id the secret's one value takes when a second is added: none to take when
  # every value has one; required, and a value id, when one has none.
  defp first_value_id(nil, _attrs, _changeset), do: {:ok, nil}

  defp first_value_id(%Value{} = unnamed, attrs, changeset) do
    first =
      unnamed
      |> Ecto.Changeset.cast(%{"value_id" => attrs["first_value_id"]}, [:value_id])
      |> Value.value_id_changeset(:required)

    cond do
      not first.valid? ->
        {:error, copy_errors(changeset, first, :value_id, :first_value_id)}

      Ecto.Changeset.get_field(first, :value_id) == Ecto.Changeset.get_field(changeset, :value_id) ->
        {:error,
         Ecto.Changeset.add_error(
           changeset,
           :value_id,
           dgettext_noop("errors", "is the value ID the first value takes")
         )}

      true ->
        {:ok, Ecto.Changeset.get_field(first, :value_id)}
    end
  end

  defp rename_first(_scope, _secret, nil, nil), do: :ok

  defp rename_first(scope, secret, %Value{} = unnamed, value_id) do
    case reencrypt(scope, secret, unnamed, value_id) do
      {:ok, _row} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  rename_value/4 gives a secret's value another value id (`secret.write`; for an
  organisation's secret, the edition's `:write`), and encrypts it again under the new one,
  which its associated data binds. `{:ok, secret}`, or `{:error, refusal}`: `:not_found` for
  a value id the secret does not have, a changeset whose error is on `value_id`,
  `{:in_use, uses}` for a value something uses by its value id, `:package_source` for the
  value of a secret with hosts, which has no value id.
  """
  @spec rename_value(Scope.t(), Secret.t(), String.t() | nil, String.t(), keyword) ::
          {:ok, Secret.t()} | {:error, refusal}
  def rename_value(%Scope{} = scope, %Secret{} = secret, value_id, new_value_id, opts \\ []) do
    # The value id as it will be stored: what the no-op compare, the associated data and
    # the audit entry all take.
    new_value_id = Value.normalise_value_id(new_value_id)

    write_secret(scope, secret, opts, fn scope, current ->
      case fetch_value(current, value_id) do
        {:ok, %Value{value_id: ^new_value_id}} ->
          {:ok, current}

        {:ok, row} ->
          with :ok <- not_package_source(current),
               :ok <- not_in_use(value_uses(current, value_id)),
               {:ok, _row} <- reencrypt(scope, current, row, new_value_id),
               {:ok, current} <- touch(scope, current),
               {:ok, _entry} <-
                 entry(opts, scope, current, %{
                   before: %{value_id: value_id},
                   after: %{value_id: new_value_id},
                   details:
                     level(current, %{
                       change: "value_renamed",
                       secret_id: current.public_id,
                       name: current.name
                     })
                 }) do
            {:ok, current}
          end

        {:error, reason} ->
          {:error, reason}
      end
    end)
    |> reload()
  end

  @doc """
  delete_value/3 deletes a secret's value (`secret.write`; for an organisation's secret, the
  edition's `:write`). `{:ok, secret}`, or `{:error, refusal}`: `:not_found` for a value id
  the secret does not have, `:last_value` for its only value, which goes only with the
  secret, `{:in_use, uses}` for a value something uses.
  """
  @spec delete_value(Scope.t(), Secret.t(), String.t() | nil, keyword) ::
          {:ok, Secret.t()} | {:error, refusal}
  def delete_value(%Scope{} = scope, %Secret{} = secret, value_id, opts \\ []) do
    write_secret(scope, secret, opts, fn scope, current ->
      with {:ok, row} <- fetch_value(current, value_id),
           :ok <- not_last(current),
           :ok <- not_in_use(value_uses(current, value_id)),
           {:ok, _row} <- Repo.delete(row),
           {:ok, current} <- touch(scope, current),
           {:ok, _entry} <-
             entry(opts, scope, current, %{
               before: %{value_id: value_id},
               details:
                 level(current, %{
                   change: "value_deleted",
                   secret_id: current.public_id,
                   name: current.name
                 })
             }) do
        {:ok, current}
      end
    end)
    |> reload()
  end

  defp not_last(%Secret{values: [_one]}), do: {:error, :last_value}
  defp not_last(%Secret{}), do: :ok

  @doc """
  delete_secret/2 deletes a secret with its values (`secret.write`; for an organisation's
  secret, the edition's `:write`). `{:ok, secret}`, the secret as it was, or
  `{:error, refusal}`: `{:in_use, uses}` for a secret something uses
  (`Apiary.Secrets.Usage`).
  """
  @spec delete_secret(Scope.t(), Secret.t()) :: {:ok, Secret.t()} | {:error, refusal}
  def delete_secret(%Scope{} = scope, %Secret{} = secret) do
    scope
    |> write_secret(secret, [release: true], &deleted/2)
    |> reload_deleted()
  end

  @doc """
  lock_secret/2 locks an organisation's or a workspace's secret's name against the levels
  below it (`secret.write`; for an organisation's secret, the edition's `:write`), as
  `Apiary.Variables.lock_variable/2` locks a variable's: their secrets and variables of
  the name are set aside. `{:ok, secret}`, or `{:error, refusal}`, `:not_found` for a
  target's secret or a model provider's keys. A secret already locked is left as it is,
  with no entry.
  """
  @spec lock_secret(Scope.t(), Secret.t()) :: {:ok, Secret.t()} | {:error, refusal}
  def lock_secret(%Scope{} = scope, %Secret{} = secret), do: set_lock(scope, secret, true)

  @doc """
  unlock_secret/2 unlocks a secret that `lock_secret/2` locked: what it set aside is in
  force again. `{:ok, secret}`, or `{:error, refusal}` as `lock_secret/2` answers.
  """
  @spec unlock_secret(Scope.t(), Secret.t()) :: {:ok, Secret.t()} | {:error, refusal}
  def unlock_secret(%Scope{} = scope, %Secret{} = secret), do: set_lock(scope, secret, false)

  # shortcut: a lock, an unlock, a deletion or a rename of a secret does not check the run
  # limits of the targets whose variables it sets aside or puts back; a run over them stops
  # at its claim. Replace once secrets reach runs and count toward the limits.
  defp set_lock(scope, secret, locked) do
    scope
    |> write_secret(secret, [release: true], fn scope, current ->
      cond do
        not is_nil(current.target_id) ->
          {:error, :not_found}

        current.locked == locked ->
          {:ok, current}

        true ->
          with {:ok, updated} <-
                 current
                 |> Ecto.Changeset.change(locked: locked, updated_by_id: scope.user.id)
                 |> Repo.update(),
               {:ok, _entry} <-
                 Audit.record(Repo, scope, :"secret.write", updated, %{
                   before: %{name: current.name, locked: current.locked},
                   after: %{name: updated.name, locked: updated.locked},
                   details:
                     level(updated, %{
                       change: if(locked, do: "locked", else: "unlocked"),
                       secret_id: updated.public_id,
                       name: updated.name
                     })
                 }) do
            {:ok, updated}
          end
      end
    end)
    |> reload()
  end

  # A secret deleted with its values, once nothing uses it, and its entry. The values'
  # rows are locked `FOR UPDATE` in the order of their ids before the delete, whose
  # cascade would lock them in an order the statement does not fix: a secrets request
  # takes the rows of a run's keys `FOR KEY SHARE` in that order too
  # (`Apiary.ModelKeys.keep_copies/2`), so the two cannot deadlock.
  defp deleted(scope, current, opts \\ []) do
    with :ok <- not_in_use(Usage.uses(Repo, current)),
         _ids = lock_values(current),
         {:ok, deleted} <- Repo.delete(current),
         {:ok, _entry} <-
           entry(opts, scope, deleted, %{
             before: %{name: deleted.name, value_ids: Enum.map(current.values, & &1.value_id)},
             details:
               level(deleted, %{
                 change: "deleted",
                 secret_id: deleted.public_id,
                 name: deleted.name
               })
           }) do
      {:ok, %{deleted | values: current.values}}
    end
  end

  defp lock_values(%Secret{id: id}) do
    Repo.all(
      from v in Value, where: v.secret_id == ^id, order_by: v.id, lock: "FOR UPDATE", select: v.id
    )
  end

  defp reload_deleted({:error, %Ecto.Changeset{} = changeset}), do: {:error, scrub(changeset)}
  defp reload_deleted(other), do: other

  defp not_in_use([]), do: :ok
  defp not_in_use(uses), do: {:error, {:in_use, uses}}

  # A change's `secret.write` entry; none for a model provider's keys, whose provider's
  # `provider.write` entry records the change (`Apiary.Connections`).
  defp entry(opts, scope, %Secret{} = secret, attrs) do
    if opts[:provider],
      do: {:ok, nil},
      else: Audit.record(Repo, scope, :"secret.write", secret, attrs)
  end

  defp value_uses(%Secret{} = secret, value_id),
    do: Enum.filter(Usage.uses(Repo, secret), &(&1.value_id == value_id))

  ## A model provider's keys

  @doc """
  create_provider_keys/3 stores a new secret whose values are the keys of a model
  provider, at `place`: `:organisation`, a secret of the scope's organisation, without a
  workspace; or `:workspace`, a secret of the scope's workspace. `attrs` has `name` and
  `values`, a list of maps of `value_id` and `value`, each value id required, as
  `create_secret/3` takes several values. `{:ok, secret}`, or `{:error, refusal}` as
  `create_secret/3` answers; `:not_found` for `:workspace` with a scope whose workspace
  is not of its organisation or is marked for deletion. It leaves no `secret.write` entry:
  the provider's `provider.write` entry records it. Each value keeps a hint of its last 4
  characters (`Apiary.Secrets.Value.hint/1`) unless `opts` has `hint: false`, as it does
  for the keys of a provider whose keys are sign-ins.

  With `copy: {from, row_id}` in `opts`, the secret's one value is a copy of the key of
  the provider `from` whose row id is `row_id`, made as `copy_provider_key/4` makes it,
  and `values` is not read; `:not_found` for a row id that is not a key of `from`.

  `Apiary.Connections` calls it in the transaction that adds the provider, after the
  organisation's integrations lock; it asks `Apiary.Access` for `provider.write` with the
  `factory` feature, not the edition or `secret.write`. Then it takes, for
  `:organisation`, the organisation's advisory lock for its secrets; for `:workspace`, the
  workspace's row `FOR NO KEY UPDATE`, as every write of a workspace's secrets does, so
  the workspace's first secret makes its data key alone.
  """
  @spec create_provider_keys(Scope.t(), map, :organisation | :workspace, keyword) ::
          {:ok, Secret.t()} | {:error, refusal}
  def create_provider_keys(scope, attrs, place \\ :organisation, opts \\ [])

  def create_provider_keys(
        %Scope{organisation: %Organisation{id: organisation_id}} = scope,
        attrs,
        place,
        opts
      )
      when place in [:organisation, :workspace] do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    Repo.transact(fn ->
      with :ok <- provider_verdict(scope),
           {:ok, workspace_id} <- keys_place(scope, place) do
        secret = %Secret{organisation_id: organisation_id, workspace_id: workspace_id}

        with {:ok, secret} <- new_keys(scope, secret, attrs, opts),
             :ok <- start_key_counter(secret) do
          {:ok, secret}
        end
      end
    end)
    |> reload()
  end

  def create_provider_keys(_scope, _attrs, _place, _opts), do: {:error, :not_found}

  defp new_keys(scope, secret, attrs, opts) do
    case Keyword.get(opts, :copy) do
      {%Connection{} = from, row_id} ->
        with {:ok, source, source_secret} <- provider_key_row(scope, from, row_id),
             {:ok, secret} <-
               %{
                 secret
                 | public_id: PublicId.generate("sec"),
                   created_by_id: scope.user.id,
                   updated_by_id: scope.user.id
               }
               |> Secret.changeset(%{"name" => attrs["name"]})
               |> PublicId.Insert.insert(),
             {:ok, _row} <- insert_copy(scope, secret, source, source_secret),
             do: {:ok, secret}

      nil ->
        new_secret(
          scope,
          secret,
          %{"name" => attrs["name"], "values" => List.wrap(attrs["values"])},
          :ok,
          provider: :new,
          hint: Keyword.get(opts, :hint, true)
        )
    end
  end

  # The counter of `next_key_id/1` starts at the highest `key-<n>` the new secret's keys have.
  defp start_key_counter(%Secret{id: id}) do
    highest =
      from(v in Value, where: v.secret_id == ^id, select: v.value_id)
      |> Repo.all()
      |> Value.highest_key_number()

    Repo.update_all(from(s in Secret, where: s.id == ^id), set: [last_key_number: highest])
    :ok
  end

  # The level of a new provider's keys, its lock taken: `{:ok, nil}` for the
  # organisation's, `{:ok, workspace_id}` for the scope's workspace's.
  defp keys_place(%Scope{organisation: %Organisation{id: organisation_id}}, :organisation) do
    :ok = lock_organisation_secrets(organisation_id)
    {:ok, nil}
  end

  defp keys_place(
         %Scope{
           organisation: %Organisation{id: organisation_id},
           workspace: %Workspace{id: workspace_id}
         },
         :workspace
       ) do
    case Repo.one(
           from w in Workspace,
             where:
               w.id == ^workspace_id and w.organisation_id == ^organisation_id and
                 is_nil(w.deletion_marked_at),
             lock: "FOR NO KEY UPDATE",
             select: w.id
         ) do
      nil -> {:error, :not_found}
      id -> {:ok, id}
    end
  end

  defp keys_place(_scope, :workspace), do: {:error, :not_found}

  @doc """
  delete_provider_keys/3 deletes the secret of a model provider's keys with its values,
  once nothing else uses it: the secret that the provider's row, read again in the scope's
  organisation, links, of the organisation or of a workspace. Its secret's row locked, it
  runs `unlink`, a function that deletes the provider's row and answers `{:ok, deleted}`,
  then deletes the secret. `{:ok, secret}`, or `{:error, refusal}`: `:not_found` where the
  scope's organisation has no such provider or the provider links no secret. It leaves no
  `secret.write` entry: the provider's `provider.write` entry records it.

  `Apiary.Connections` calls it in the transaction that deletes the provider, with the
  provider's row held `FOR UPDATE`; it asks `Apiary.Access` for `provider.write` with
  the `factory` feature, not the edition, then takes, for an organisation's secret, the
  organisation's advisory lock for its secrets, and the secret's row.
  """
  @spec delete_provider_keys(Scope.t(), Connection.t(), (-> {:ok, term} | {:error, term})) ::
          {:ok, Secret.t()} | {:error, refusal}
  def delete_provider_keys(%Scope{} = scope, %Connection{} = provider, unlink)
      when is_function(unlink, 0) do
    case linked_keys(scope, provider) do
      nil ->
        {:error, :not_found}

      secret_id ->
        scope
        |> write_secret(%Secret{id: secret_id}, [provider: provider], fn
          scope, current ->
            with {:ok, _unlinked} <- unlink.(),
                 do: deleted(scope, current, provider: provider)
        end)
        |> reload_deleted()
    end
  end

  # The row id of the secret that `provider`, read in the scope's organisation, links as
  # its keys; nil for none.
  defp linked_keys(%Scope{organisation: %Organisation{id: organisation_id}}, %Connection{id: id})
       when is_binary(id) do
    Repo.one(
      from c in Connection,
        where:
          c.id == ^id and c.organisation_id == ^organisation_id and
            not is_nil(c.provider_kind),
        select: c.secret_id
    )
  end

  defp linked_keys(_scope, _provider), do: nil

  @doc """
  copy_provider_key/4 writes a copy of the key of the model provider `from` whose value
  has the row id `row_id` (`secret_values.id`) into the keys of the provider `to`, under
  the key's value id, as `add_value/4` adds a value to them: `Apiary.Connections` moves a
  key to the provider of other workspaces with it. The copy is decrypted under the data
  key of `from`'s keys and encrypted again under the data key of `to`'s keys, bound to
  their secret and the value id, in this function and nowhere else; it keeps the key's
  hint, its label, the time its value was set (`value_set_at`) and the time it was added
  (`inserted_at`), which orders the keys of a list and of a run. The key's row in
  `from`'s keys stays: the caller removes it.

  `{:ok, secret}`, `to`'s keys with their values, or `{:error, refusal}`: `:not_found`
  where either provider links no secret of the scope's organisation, or for a row id
  that is not a key of `from`; `:other_key_group` where `from` and `to` are not of one
  key group (`Apiary.ModelKeys.Group.same?/2`); `:too_many_values` past `max_values/0`;
  a value changeset whose error is on `value_id` for a value id that `to`'s keys have;
  `:key_unavailable` when the key cannot be decrypted. It leaves no `secret.write` entry:
  the provider's `provider.write` entry records the move.
  """
  @spec copy_provider_key(Scope.t(), Connection.t(), Ecto.UUID.t(), Connection.t()) ::
          {:ok, Secret.t()} | {:error, refusal}
  def copy_provider_key(
        %Scope{} = scope,
        %Connection{} = from,
        row_id,
        %Connection{secret_id: secret_id} = to
      ) do
    write_secret(scope, %Secret{id: secret_id}, [provider: to], fn scope, current ->
      with :ok <- room_for_another(current),
           {:ok, source, source_secret} <- provider_key_row(scope, from, row_id, to),
           {:ok, _row} <- insert_copy(scope, current, source, source_secret),
           {:ok, current} <- touch(scope, current) do
        {:ok, current}
      end
    end)
    |> reload()
  end

  # The row of the key `row_id` of the provider `from`, with the secret it is a value of:
  # the provider, the secret and the row each read in the scope's organisation. With `to`,
  # a provider of the organisation, only where `from` and `to` are of one key group
  # (`Apiary.ModelKeys.Group.same?/2`), as their rows have it, else `:other_key_group`.
  defp provider_key_row(scope, %Connection{} = from, row_id, to \\ nil) do
    %Scope{organisation: %Organisation{id: organisation_id}} = scope

    with %Connection{secret_id: secret_id} = from_row when is_binary(secret_id) <-
           provider_row(scope, from),
         :ok <- same_group(scope, from_row, to),
         {:ok, row_id} <- Ecto.UUID.cast(row_id),
         %Secret{} = secret <-
           Repo.one(
             from s in Secret, where: s.id == ^secret_id and s.organisation_id == ^organisation_id
           ),
         %Value{} = row <-
           Repo.one(
             from v in Value,
               where:
                 v.id == ^row_id and v.secret_id == ^secret_id and
                   v.organisation_id == ^organisation_id
           ) do
      {:ok, row, secret}
    else
      {:error, reason} -> {:error, reason}
      _not_a_key -> {:error, :not_found}
    end
  end

  # The row of the model provider `provider` in the scope's organisation, else nil.
  defp provider_row(%Scope{organisation: %Organisation{id: organisation_id}}, %Connection{
         id: id
       })
       when is_binary(id) do
    Repo.one(
      from c in Connection,
        where:
          c.id == ^id and c.organisation_id == ^organisation_id and not is_nil(c.provider_kind)
    )
  end

  defp provider_row(_scope, _provider), do: nil

  defp same_group(_scope, _from_row, nil), do: :ok

  defp same_group(scope, from_row, %Connection{} = to) do
    case provider_row(scope, to) do
      %Connection{} = to_row ->
        if Group.same?(from_row, to_row), do: :ok, else: {:error, :other_key_group}

      nil ->
        {:error, :not_found}
    end
  end

  # A new value of `secret` with the plaintext of `source`, a value of `source_secret`,
  # under the value id of `source`, encrypted under the data key of `secret`'s level and
  # bound to `secret` and that value id. The plaintext stays in this function.
  defp insert_copy(scope, %Secret{} = secret, %Value{} = source, %Secret{} = source_secret) do
    with {:ok, key} <- unwrap(key_of(source)),
         {:ok, plaintext} <- decrypt_row(key, source_secret, source),
         {:ok, key_field, new_key} <- data_key(secret) do
      {nonce, ciphertext} = Cipher.encrypt(new_key, value_aad(secret, source.value_id), plaintext)

      %Value{}
      |> Ecto.Changeset.change(
        [
          value_id: source.value_id,
          nonce: nonce,
          ciphertext: ciphertext,
          hint: source.hint,
          label: source.label,
          value_set_at: source.value_set_at,
          inserted_at: source.inserted_at,
          organisation_id: secret.organisation_id,
          workspace_id: secret.workspace_id,
          secret_id: secret.id,
          created_by_id: scope.user.id,
          updated_by_id: scope.user.id
        ] ++ key_field
      )
      |> Value.value_id_changeset(:required)
      |> Repo.insert()
      |> case do
        {:ok, row} -> {:ok, row}
        {:error, changeset} -> {:error, scrub(changeset)}
      end
    end
  end

  # The organisation's answer for a model provider's keys: `provider.write`, with the
  # `factory` feature shown to the scope.
  defp provider_verdict(%Scope{organisation: %Organisation{} = organisation} = scope) do
    if Features.visible?(scope, :factory),
      do: Access.check(scope, :"provider.write", organisation),
      else: {:error, :not_found}
  end

  defp provider_verdict(_scope), do: {:error, :not_found}

  ## Sealing

  @doc """
  reveal_for_sealing/3 is the plaintext of a stored value, for the secrets endpoint to seal
  to the gateway's key, and for nothing else: with `reveal_run_secret/2` and the reveal
  of a model provider's key, one of the functions that return a value. The
  value is the secret with the public id `secret_id` of `place`, a workspace or an
  organisation, at that level only, and its value with `value_id`, nil for a secret's one
  value without one. A workspace's reveal never finds its organisation's secret, nor an
  organisation's a workspace's.

  `{:ok, plaintext}`; `{:error, :not_found}` for a secret or a value the place does not
  have at its level; `{:error, :login}` for the secret of a model provider whose keys are
  sign-ins, whose documents have a refresh token (`Apiary.ModelKeys.reveal_for_sealing/4`
  seals their access token alone); `{:error, :unavailable}` when the value cannot be decrypted: the
  data key was wrapped under a key the instance does not hold, or the row is not the one
  that was written (moved to another secret, workspace, organisation or value id, or
  changed), with a line in the log that names the secret and the value id, never the
  value. For an organisation, the edition is asked first, `:seal` with a nil scope
  (`c:Apiary.Edition.organisation_secrets/2`), and its refusal is the answer, as it is.

  It asks nothing of `Apiary.Access`, and is, with `reveal_run_secret/2` and the reveal
  of a model provider's key, one of the functions of this module that do not: it is the
  server's sealing path,
  called by the secrets endpoint once it has verified the gateway's signed request and
  decided what that gateway may receive, with no person's scope to check. The plaintext
  goes into the seal and nowhere else: not into a log, an assign, a process's state or an
  error.
  """
  @spec reveal_for_sealing(%Workspace{} | %Organisation{}, String.t(), String.t() | nil) ::
          {:ok, binary} | {:error, Access.reason() | :unavailable | :login}
  def reveal_for_sealing(
        %Workspace{id: workspace_id, organisation_id: organisation_id},
        secret_id,
        value_id
      )
      when is_binary(secret_id) and (is_binary(value_id) or is_nil(value_id)) do
    from(v in Value,
      join: s in Secret,
      on: s.id == v.secret_id,
      join: k in DataKey,
      on: k.id == v.data_key_id,
      where:
        s.organisation_id == ^organisation_id and s.workspace_id == ^workspace_id and
          is_nil(s.target_id) and s.public_id == ^secret_id,
      select: {v, k}
    )
    |> reveal(organisation_id, workspace_id, secret_id, value_id)
  end

  def reveal_for_sealing(%Organisation{id: organisation_id}, secret_id, value_id)
      when is_binary(secret_id) and (is_binary(value_id) or is_nil(value_id)) do
    with :ok <- Edition.organisation_secrets(nil, :seal) do
      from(v in Value,
        join: s in Secret,
        on: s.id == v.secret_id and s.organisation_id == v.organisation_id,
        join: k in OrganisationDataKey,
        on: k.id == v.organisation_data_key_id and k.organisation_id == v.organisation_id,
        where:
          s.organisation_id == ^organisation_id and is_nil(s.workspace_id) and
            is_nil(v.workspace_id) and s.public_id == ^secret_id,
        select: {v, k}
      )
      |> reveal(organisation_id, nil, secret_id, value_id)
    end
  end

  @doc """
  run_secrets/3 is how the stored secrets `entries` reach a run of `place`, a workspace of
  an organisation and its target, nil for none: each entry `%{name:, set_by:}` a secret
  in force for the run (`Apiary.Variables.for_run_with_secrets/2`), read at the level
  that set it, `:above` the organisation's, `:workspace` the workspace's, `:target` the
  target's. `%{hosts: hosts, session: session}`, each a list of `%{secret_id:, name:,
  source:, fingerprint:}`, in the order of the names, compared in lower case: `hosts` the
  secrets with hosts (`source`, an `Apiary.Secrets.PackageSource`), and `session` the
  secrets without (`source` nil). A secret with hosts whose name Forager refuses as a
  placeholder (`Apiary.Variables.Denied.denied?/1`, or a model key's name), a secret
  without hosts whose name Forager leaves out (`Apiary.Variables.Denied.left_out?/1`), a
  secret with several values, a model provider's keys,
  an organisation's secret where the edition does not seal them
  (`c:Apiary.Edition.organisation_secrets/2`, `:seal`), and an entry with no row at its
  level are in neither list. `fingerprint` is that of the secret's one value
  (`reveal_run_secret/2`); no value is decrypted.

  With `lock: true`, for a run's claim, the secrets' rows are locked `FOR SHARE`, in the
  order of their ids, until the caller's transaction ends: a change of a secret's value,
  of its hosts, or its deletion waits for the claim, so the rows a claim writes name
  secrets that exist, with the fingerprint of the value they have. It asks nothing of
  `Apiary.Access`: its callers are the claim and the wait for variables.
  """
  @spec run_secrets(
          %{organisation_id: Ecto.UUID.t(), workspace_id: Ecto.UUID.t()},
          [%{name: String.t(), set_by: :above | :workspace | :target}],
          keyword
        ) :: %{hosts: [map], session: [map]}
  def run_secrets(place, entries, opts \\ [])

  def run_secrets(_place, [], _opts), do: %{hosts: [], session: []}

  def run_secrets(
        %{organisation_id: organisation_id, workspace_id: workspace_id} = place,
        entries,
        opts
      ) do
    target_id = Map.get(place, :target_id)
    wanted = Map.new(entries, &{{&1.set_by, String.downcase(&1.name)}, &1.name})
    keys = wanted |> Map.keys() |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
    organisation? = Edition.organisation_secrets(nil, :seal) == :ok

    places =
      if target_id,
        do:
          dynamic(
            [s],
            s.workspace_id == ^workspace_id and
              (is_nil(s.target_id) or s.target_id == ^target_id)
          ),
        else: dynamic([s], s.workspace_id == ^workspace_id and is_nil(s.target_id))

    places = if organisation?, do: dynamic([s], ^places or is_nil(s.workspace_id)), else: places

    query =
      from s in Secret,
        where: s.organisation_id == ^organisation_id,
        where: fragment("lower(?)", s.name) in ^keys,
        where: ^places,
        where:
          s.id not in subquery(
            from c in Connection,
              where: c.organisation_id == ^organisation_id and not is_nil(c.secret_id),
              select: c.secret_id
          ),
        order_by: [asc: s.id]

    query = if opts[:lock], do: lock(query, "FOR SHARE"), else: query

    secrets =
      query
      |> Repo.all()
      |> Enum.flat_map(fn secret ->
        case Map.fetch(wanted, {level_of(secret), String.downcase(secret.name)}) do
          {:ok, name} -> [{name, secret}]
          :error -> []
        end
      end)

    ids = Enum.map(secrets, fn {_name, secret} -> secret.id end)

    values =
      from(v in Value, where: v.secret_id in ^ids, select: {v.secret_id, v.nonce, v.ciphertext})
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0))

    sources =
      Map.new(Repo.all(from p in PackageSource, where: p.secret_id in ^ids), &{&1.secret_id, &1})

    delivered =
      for {name, secret} <- secrets,
          [{_id, nonce, ciphertext}] <- [Map.get(values, secret.id, [])] do
        %{
          secret_id: secret.id,
          name: name,
          source: Map.get(sources, secret.id),
          fingerprint: fingerprint(nonce, ciphertext)
        }
      end
      |> Enum.sort_by(&{String.downcase(&1.name), &1.secret_id})

    %{
      hosts: Enum.filter(delivered, &(&1.source && not placeholder_refused?(&1.name))),
      session: Enum.filter(delivered, &(is_nil(&1.source) and not Denied.left_out?(&1.name)))
    }
  end

  # Whether Forager refuses `name` as a placeholder: a name of the deny list's names or
  # patterns, or of its model keys, which a runtime reads its key from. A forge token's
  # name takes a placeholder.
  defp placeholder_refused?(name) do
    upcased = String.upcase(name)
    Denied.denied?(name) or Enum.any?(Denied.model_keys(), &(String.upcase(&1) == upcased))
  end

  # The level of the chain a secret is at, as `Apiary.Variables.Resolution` names it.
  defp level_of(%Secret{workspace_id: nil}), do: :above
  defp level_of(%Secret{target_id: nil}), do: :workspace
  defp level_of(%Secret{}), do: :target

  @doc """
  reveal_run_secret/2 is the plaintext of the one value of the secret with the row id
  `secret_id`, for the secrets endpoint to seal to the gateway's key as a secret a run's
  claim gave the run (`run_secrets/3`), and for nothing else, with the value's
  fingerprint: `{:ok, plaintext, fingerprint}`. The secret is read in the chain of
  `place`, the run's organisation and workspace and the target the claim read the secret
  for (`run_secrets`), nil for none, and nowhere else: an
  organisation's secret where the edition seals them (`:seal`), under the organisation's
  data key; a secret of the run's workspace, or of its target, under the workspace's.

  The fingerprint is the SHA-256 of the nonce and the ciphertext of the row that was
  decrypted, 32 bytes. A new value has a new nonce, so the fingerprint changes with every
  write of the value, and says nothing of the value. The caller compares it with the one
  the run's claim stored.

  `{:error, :not_found}` for a secret that is gone, is outside the chain, is a model
  provider's keys, or has no value or several; `{:error, :unavailable}` when the value
  cannot be decrypted, as `reveal_for_sealing/3` says; the edition's refusal for an
  organisation's secret, as it is. It asks nothing of `Apiary.Access`, as
  `reveal_for_sealing/3` does not: the secrets endpoint has verified the gateway's signed
  request and decided what that gateway may receive. The plaintext goes into the seal and
  nowhere else.
  """
  @spec reveal_run_secret(
          %{
            organisation_id: Ecto.UUID.t(),
            workspace_id: Ecto.UUID.t(),
            target_id: Ecto.UUID.t() | nil
          },
          Ecto.UUID.t()
        ) :: {:ok, binary, binary} | {:error, term}
  def reveal_run_secret(
        %{organisation_id: organisation_id, workspace_id: workspace_id, target_id: target_id},
        secret_id
      )
      when is_binary(organisation_id) and is_binary(workspace_id) and is_binary(secret_id) do
    with %Secret{} = secret <-
           Repo.one(
             from s in Secret,
               where: s.id == ^secret_id and s.organisation_id == ^organisation_id
           ),
         :ok <- in_chain(secret, workspace_id, target_id),
         false <- Usage.provider_keys?(secret.id),
         [%Value{} = row] <- Repo.all(from v in Value, where: v.secret_id == ^secret.id),
         {:ok, data_key} <- sealing_key(secret, row),
         {:ok, plaintext} <-
           decrypt_for_sealing(
             row,
             data_key,
             organisation_id,
             secret.workspace_id,
             secret.public_id
           ) do
      {:ok, plaintext, fingerprint(row.nonce, row.ciphertext)}
    else
      {:error, reason} -> {:error, reason}
      _other -> {:error, :not_found}
    end
  end

  defp in_chain(%Secret{workspace_id: nil}, _workspace_id, _target_id),
    do: Edition.organisation_secrets(nil, :seal)

  defp in_chain(%Secret{workspace_id: workspace_id, target_id: nil}, workspace_id, _target_id),
    do: :ok

  defp in_chain(
         %Secret{workspace_id: workspace_id, target_id: target_id},
         workspace_id,
         target_id
       )
       when is_binary(target_id),
       do: :ok

  defp in_chain(_secret, _workspace_id, _target_id), do: {:error, :not_found}

  # The data key of the value `row` of `secret`, at the secret's level: the organisation's
  # for an organisation's secret, the workspace's otherwise, each of the secret's place.
  defp sealing_key(%Secret{workspace_id: nil, organisation_id: organisation_id}, %Value{
         organisation_data_key_id: id
       })
       when is_binary(id) do
    case Repo.one(
           from k in OrganisationDataKey,
             where: k.id == ^id and k.organisation_id == ^organisation_id
         ) do
      %OrganisationDataKey{} = key -> {:ok, key}
      nil -> {:error, :not_found}
    end
  end

  defp sealing_key(%Secret{workspace_id: workspace_id}, %Value{data_key_id: id})
       when is_binary(workspace_id) and is_binary(id) do
    case Repo.one(from k in DataKey, where: k.id == ^id and k.workspace_id == ^workspace_id) do
      %DataKey{} = key -> {:ok, key}
      nil -> {:error, :not_found}
    end
  end

  defp sealing_key(_secret, _row), do: {:error, :not_found}

  defp fingerprint(nonce, ciphertext), do: :crypto.hash(:sha256, nonce <> ciphertext)

  # With the `factory` feature: reveal_key_and_set_at/2 is the plaintext of the key of the
  # model provider `provider`, a row of `Apiary.Connections` the caller has read and
  # checked (`Apiary.Connections.intact?/1`), whose row id (`secret_values.id`) is
  # `secret_value_id`, and the time the revealed value was set (`secret_values.value_set_at`),
  # read from the same row: `{:ok, plaintext, value_set_at}`. It is for the gate alone
  # (`Apiary.ModelKeys.reveal_for_sealing/4`). The key is a value of the secret that the
  # provider's row links (`secret_id`), read at the level that secret is at, as
  # `reveal_for_sealing/3` reads it, with the same results: for the organisation's secret,
  # under the organisation's data key; for a workspace's, under that workspace's data key.
  # The caller checks that the run is of that workspace (`provider_keys_workspace/1`). The
  # edition is not called: the core keeps the provider's keys whatever the edition returns
  # for the organisation's other secrets. The key is decrypted under the value id it has
  # now, which its associated data binds, so a key renamed since a run's claim is revealed.
  # `{:error, :not_found}` for a provider that links no secret, and for a key that is not a
  # value of that secret, or is gone; `{:error, :login}` for a key of a provider whose API
  # has `oauth_refresh`, a login whose document `Apiary.ModelKeys.Login` alone reads
  # (`reveal_login/2`); the gate seals only its access token. The catalogue entry decides
  # `{:error, :login}`, not a row of the key: a key of such a provider is never revealed, so
  # a login that has no row yet is not sealed whole, refresh token included.
  @doc false
  @spec reveal_key_and_set_at(Connection.t(), Ecto.UUID.t()) ::
          {:ok, binary, DateTime.t()} | {:error, :not_found | :unavailable | :login}
  def reveal_key_and_set_at(%Connection{provider_kind: kind} = provider, secret_value_id) do
    if Login.provider?(kind),
      do: {:error, :login},
      else: reveal_key_row(provider, secret_value_id)
  end

  def reveal_key_and_set_at(_provider, _secret_value_id), do: {:error, :not_found}

  # reveal_key_row/2 is `reveal_row/2` with the time the value was set.
  defp reveal_key_row(provider, secret_value_id) do
    with {:ok, plaintext, %Value{value_set_at: value_set_at}} <-
           reveal_row(provider, secret_value_id),
         do: {:ok, plaintext, value_set_at}
  end

  # reveal_login/2 is the plaintext of the key `secret_value_id` of `provider`, a provider
  # whose API has `oauth_refresh`: the document of its login, for `Apiary.ModelKeys.Login`
  # alone, which sends the refresh token to the provider. `{:error, :not_found}` for a
  # provider whose keys are not logins, and as `reveal_key_and_set_at/2` for a key that
  # is gone. The plaintext goes to the token endpoint and nowhere else.
  @doc false
  @spec reveal_login(Connection.t(), Ecto.UUID.t()) ::
          {:ok, binary} | {:error, :not_found | :unavailable}
  def reveal_login(%Connection{} = provider, secret_value_id) do
    with {:ok, plaintext, _snapshot} <- reveal_login_snapshot(provider, secret_value_id),
         do: {:ok, plaintext}
  end

  # reveal_login_snapshot/2 is `reveal_login/2` with what a refresh starts from:
  # `{:ok, plaintext, %{value_id:, value_set_at:}}`, read from the same row, so
  # `write_refreshed_key/4` can tell that the value is still the one the refresh used: no
  # new value was pasted since. `value_id` is the key's name when the refresh started; a
  # rename changes it, and the write reads the name again.
  @doc false
  @spec reveal_login_snapshot(Connection.t(), Ecto.UUID.t()) ::
          {:ok, binary, %{value_id: String.t(), value_set_at: DateTime.t() | nil}}
          | {:error, :not_found | :unavailable}
  def reveal_login_snapshot(%Connection{provider_kind: kind} = provider, secret_value_id) do
    with true <- Login.provider?(kind),
         {:ok, plaintext, %Value{} = row} <- reveal_row(provider, secret_value_id) do
      {:ok, plaintext, %{value_id: row.value_id, value_set_at: row.value_set_at}}
    else
      false -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  # login_value_id/2 is the value id (the key's name) the key `secret_value_id` of
  # `provider` has now, or nil for a key that is gone: for the audit entry of a refresh,
  # which names the key as it is named when the entry is written. The caller holds the
  # secret's lock, so a rename cannot run between this read and the entry.
  @doc false
  @spec login_value_id(Connection.t(), Ecto.UUID.t()) :: String.t() | nil
  def login_value_id(%Connection{} = provider, secret_value_id) do
    with {:ok, row_id} <- cast_row_id(secret_value_id),
         {query, _secret_id, _workspace_id} <- provider_values(provider),
         {%Value{value_id: value_id}, _data_key} when is_binary(value_id) <-
           Repo.one(where(query, [v], v.id == ^row_id)) do
      value_id
    else
      _gone -> nil
    end
  end

  # reveal_row/2 is the plaintext of the key `secret_value_id` of `provider` and its row,
  # whatever the provider's kind.
  defp reveal_row(
         %Connection{organisation_id: organisation_id, secret_id: secret_row_id} = provider,
         secret_value_id
       )
       when is_binary(organisation_id) and is_binary(secret_row_id) and
              is_binary(secret_value_id) and not is_nil(provider.provider_kind) do
    with {:ok, row_id} <- Ecto.UUID.cast(secret_value_id),
         {query, secret_id, workspace_id} <- provider_values(provider),
         {%Value{value_id: value_id} = row, data_key} when is_binary(value_id) <-
           Repo.one(where(query, [v], v.id == ^row_id)),
         {:ok, plaintext} <-
           decrypt_for_sealing(row, data_key, organisation_id, workspace_id, secret_id) do
      {:ok, plaintext, row}
    else
      {:error, :unavailable} -> {:error, :unavailable}
      _gone -> {:error, :not_found}
    end
  end

  defp reveal_row(_provider, _secret_value_id), do: {:error, :not_found}

  # write_refreshed_key/4 stores `plaintext`, a refreshed login's document, as the value of
  # the key `secret_value_id` of `provider`, for `Apiary.ModelKeys.Login` alone: the
  # instance's write, with no scope. It writes only if no new value was pasted since the
  # refresh started: the row's `value_set_at` must be the one in `from`, as
  # `reveal_login_snapshot/2` returned it, compared in the update itself. A key that is gone
  # is dropped too. A rename does not drop the result: it encrypts the value again under the
  # key's new name, so this write reads the name the row has now, which the caller's lock on
  # the secret keeps from changing, and encrypts under it, so that a rename while the call
  # ran never loses the rotated refresh token. It encrypts under the key's data key and
  # changes the ciphertext and nonce only: `value_set_at` stays, so the key's states and the
  # copies that runs hold stay (`Apiary.ModelKeys.keep_copies/2`), as a new value would
  # clear them; `updated_at` and `updated_by_id` stay too, as no person changed the value.
  # The caller holds the locks of the lock order of docs/access.md in a transaction: the
  # organisation `FOR SHARE`, the keys' secret `FOR UPDATE`, then the login's row. `:ok`, or
  # `{:error, reason}`: `:not_found` for a provider whose keys are not logins and for a key
  # that is gone, `:changed` for a value pasted since, `:unavailable` as `reveal_login/2` has
  # it, `:too_large` for a document past a value's size, `:invalid` for a text that is no
  # login's document (`Apiary.ModelKeys.Login.document?/1`).
  @doc false
  @spec write_refreshed_key(
          Connection.t(),
          Ecto.UUID.t(),
          binary,
          %{value_set_at: DateTime.t() | nil}
        ) ::
          :ok | {:error, :not_found | :changed | :unavailable | :too_large | :invalid}
  def write_refreshed_key(
        %Connection{organisation_id: organisation_id, secret_id: secret_row_id} = provider,
        secret_value_id,
        plaintext,
        %{value_set_at: value_set_at}
      )
      when is_binary(organisation_id) and is_binary(secret_row_id) and
             is_binary(secret_value_id) and is_binary(plaintext) and
             not is_nil(provider.provider_kind) do
    with true <- Login.provider?(provider) or {:error, :not_found},
         true <- byte_size(plaintext) <= Value.value_max() or {:error, :too_large},
         true <- Login.document?(plaintext) or {:error, :invalid},
         {:ok, row_id} <- cast_row_id(secret_value_id),
         {query, secret_id, workspace_id} <- provider_values(provider) || {:error, :not_found},
         {%Value{value_id: value_id}, data_key} when is_binary(value_id) <-
           Repo.one(where(query, [v], v.id == ^row_id)) || {:error, :not_found},
         {:ok, key} <- unwrap(data_key) do
      aad = value_aad(organisation_id, workspace_id, secret_id, value_id)
      {new_nonce, ciphertext} = Cipher.encrypt(key, aad, plaintext)

      case Repo.update_all(
             from(v in Value,
               where:
                 v.id == ^row_id and v.value_id == ^value_id and
                   fragment(
                     "? IS NOT DISTINCT FROM ?",
                     v.value_set_at,
                     type(^value_set_at, :utc_datetime_usec)
                   )
             ),
             set: [nonce: new_nonce, ciphertext: ciphertext]
           ) do
        {1, _rows} -> :ok
        {0, _rows} -> {:error, :changed}
      end
    else
      {:error, :key_unavailable} -> {:error, :unavailable}
      {:error, reason} -> {:error, reason}
      _gone -> {:error, :not_found}
    end
  end

  def write_refreshed_key(_provider, _secret_value_id, _plaintext, _from),
    do: {:error, :not_found}

  defp cast_row_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, row_id} -> {:ok, row_id}
      :error -> {:error, :not_found}
    end
  end

  # The query of the values of the secret the provider's row links, at that secret's
  # level, each with its data key, `{query, secret's public id, workspace id or nil}`;
  # nil for a provider that links no secret of its organisation.
  defp provider_values(
         %Connection{organisation_id: organisation_id, secret_id: secret_row_id} = _provider
       ) do
    case Repo.one(
           from s in Secret,
             where: s.id == ^secret_row_id and s.organisation_id == ^organisation_id,
             select: {s.public_id, s.workspace_id}
         ) do
      {secret_id, nil} ->
        query =
          from(v in Value,
            join: s in Secret,
            on: s.id == v.secret_id and s.organisation_id == v.organisation_id,
            join: k in OrganisationDataKey,
            on: k.id == v.organisation_data_key_id and k.organisation_id == v.organisation_id,
            where:
              s.id == ^secret_row_id and s.organisation_id == ^organisation_id and
                is_nil(s.workspace_id) and is_nil(v.workspace_id),
            select: {v, k}
          )

        {query, secret_id, nil}

      {secret_id, workspace_id} ->
        query =
          from(v in Value,
            join: s in Secret,
            on: s.id == v.secret_id and s.workspace_id == v.workspace_id,
            join: k in DataKey,
            on: k.id == v.data_key_id and k.workspace_id == v.workspace_id,
            where:
              s.id == ^secret_row_id and s.organisation_id == ^organisation_id and
                s.workspace_id == ^workspace_id and v.workspace_id == ^workspace_id,
            select: {v, k}
          )

        {query, secret_id, workspace_id}

      nil ->
        nil
    end
  end

  @doc false
  # provider_keys_workspace/1 is the workspace whose secret the model provider
  # `provider` links as its keys: `{:ok, workspace_id}`, `{:ok, nil}` for the
  # organisation's secret, or `{:error, :not_found}` for a provider that links no secret
  # of its organisation. Read without a lock: a secret never moves to another level. The
  # secrets endpoint seals a workspace's key only for a run of that workspace
  # (`Apiary.Runs.SecretsRequest`).
  @spec provider_keys_workspace(Connection.t()) ::
          {:ok, Ecto.UUID.t() | nil} | {:error, :not_found}
  def provider_keys_workspace(
        %Connection{organisation_id: organisation_id, secret_id: secret_row_id} = provider
      )
      when is_binary(organisation_id) and is_binary(secret_row_id) and
             not is_nil(provider.provider_kind) do
    case Repo.one(
           from s in Secret,
             where: s.id == ^secret_row_id and s.organisation_id == ^organisation_id,
             select: {s.workspace_id}
         ) do
      {workspace_id} -> {:ok, workspace_id}
      nil -> {:error, :not_found}
    end
  end

  def provider_keys_workspace(_provider), do: {:error, :not_found}

  defp reveal(query, organisation_id, workspace_id, secret_id, value_id) do
    query =
      if is_nil(value_id),
        do: where(query, [v], is_nil(v.value_id)),
        else: where(query, [v], v.value_id == ^value_id)

    case Repo.one(query) do
      {%Value{} = row, data_key} ->
        # The secret of a model provider whose keys are sign-ins is not sealed whole: its
        # document has the refresh token (`ModelKeys.reveal_for_sealing/4` seals the access
        # token alone).
        if login_secret?(row.secret_id),
          do: {:error, :login},
          else: decrypt_for_sealing(row, data_key, organisation_id, workspace_id, secret_id)

      nil ->
        {:error, :not_found}
    end
  end

  # Whether a model provider whose keys are sign-ins (`Apiary.ModelKeys.Login.provider?/1`)
  # links the secret.
  defp login_secret?(secret_id) do
    Repo.all(
      from c in Connection,
        where: c.secret_id == ^secret_id and not is_nil(c.provider_kind),
        select: c.provider_kind
    )
    |> Enum.any?(&Login.provider?/1)
  end

  # The plaintext of `row`, under the associated data of its value id as the row has it.
  defp decrypt_for_sealing(%Value{} = row, data_key, organisation_id, workspace_id, secret_id) do
    aad = value_aad(organisation_id, workspace_id, secret_id, row.value_id)

    # An unwrap that fails has said so in the log already.
    with {:ok, key} <- unwrap(data_key),
         {:ok, plaintext} <- Cipher.decrypt(key, aad, row.nonce, row.ciphertext) do
      {:ok, plaintext}
    else
      {:error, :key_unavailable} -> {:error, :unavailable}
      :error -> unavailable(organisation_id, workspace_id, secret_id, row.value_id)
    end
  end

  defp unavailable(organisation_id, workspace_id, secret_id, value_id) do
    Logger.error(
      "stored secret value cannot be decrypted secret_id=#{secret_id} " <>
        "value_id=#{value_id || "(none)"}: APIARY_ENCRYPTION_SECRET is not the key it was " <>
        "stored under, or the row was changed",
      LogMetadata.metadata(organisation_id, workspace_id)
    )

    {:error, :unavailable}
  end

  ## The write

  # A write to the scope's workspace: in one transaction, the organisation `FOR SHARE`,
  # the workspace `FOR NO KEY UPDATE`, the membership read again under its lock, then
  # `fun` with the scope as read and the workspace, which asks its question first; then
  # the runs of the workspace that wait for variables a write gave back to the agent
  # (`Apiary.Dispatches.release_variables/1`), told after the commit, as a write of the
  # variables does: a secret's deletion, unlock or new name can put a variable back in
  # force.
  defp write(%Scope{workspace: %Workspace{id: workspace_id}} = scope, fun) do
    result =
      Repo.transact(fn ->
        :ok = Access.lock_places(scope)

        case Repo.one(
               from w in Workspace,
                 where: w.id == ^workspace_id and w.organisation_id == ^scope.organisation.id,
                 lock: "FOR NO KEY UPDATE"
             ) do
          %Workspace{} = workspace ->
            with {:ok, written} <- fun.(Access.reload(scope, lock: :share), workspace),
                 do: {:ok, {written, Apiary.Dispatches.release_variables([workspace_id])}}

          nil ->
            {:error, :not_found}
        end
      end)

    case result do
      {:ok, {written, told}} ->
        :ok = Apiary.Dispatches.broadcast(told)
        {:ok, written}

      other ->
        other
    end
  end

  defp write(_scope, _fun), do: {:error, :not_found}

  # A write to the scope's organisation's secrets, in one transaction, in the lock order of
  # docs/access.md: the organisation `FOR SHARE` (`Access.lock_places/1`), the membership
  # read again under its locks (`Access.reload/2`, `lock: :share`), the answer for
  # `:write`, the edition's, or, for a model provider's keys (`whose` `:provider`),
  # `provider_verdict/1`; then the organisation's advisory transaction lock for its
  # secrets, which every write of them takes, so they take turns: the first secret makes
  # the data key alone, and a name is checked against the names before it. Then `fun` with
  # the scope as read and the organisation.
  defp write_organisation(
         %Scope{organisation: %Organisation{id: organisation_id}} = scope,
         whose,
         fun
       ) do
    # Asked first without a lock too, as a write of the organisation's variables is, so a
    # refused person takes no workspace's row.
    result =
      with :ok <- write_verdict(scope, whose) do
        Repo.transact(fn ->
          :ok = Access.lock_places(scope)
          workspace_ids = if whose == :release, do: lock_workspaces(organisation_id), else: []
          scope = Access.reload(scope, lock: :share)

          with %Organisation{} = organisation <-
                 Repo.get(Organisation, organisation_id) || {:error, :not_found},
               :ok <- write_verdict(scope, whose) do
            :ok = Edition.lock_organisation_variables(organisation_id)
            :ok = lock_organisation_secrets(organisation_id)

            with {:ok, written} <- fun.(scope, organisation) do
              told =
                if workspace_ids == [],
                  do: [],
                  else: Apiary.Dispatches.release_variables(workspace_ids)

              {:ok, {written, told}}
            end
          end
        end)
      end

    case result do
      {:ok, {written, told}} ->
        :ok = Apiary.Dispatches.broadcast(told)
        {:ok, written}

      other ->
        other
    end
  end

  defp write_organisation(_scope, _whose, _fun), do: {:error, :not_found}

  # The organisation's workspaces in use or restorable, `FOR NO KEY UPDATE` in the order of
  # their ids, as a write of the organisation's variables takes them: their ids.
  defp lock_workspaces(organisation_id) do
    Repo.all(
      from w in Workspace,
        where: w.organisation_id == ^organisation_id,
        where:
          is_nil(w.deletion_marked_at) or
            (is_nil(w.purge_started_at) and
               w.purge_after > fragment("(clock_timestamp() AT TIME ZONE 'UTC')")),
        order_by: w.id,
        lock: "FOR NO KEY UPDATE",
        select: w.id
    )
  end

  defp write_verdict(scope, :release), do: organisation_verdict(scope, :write)
  defp write_verdict(scope, :edition), do: organisation_verdict(scope, :write)
  defp write_verdict(scope, :provider), do: provider_verdict(scope)

  # The organisation's advisory transaction lock for its secrets, held until the
  # transaction ends. It locks no row: it is taken after every row lock of the lock order
  # but those of the rows the write changes, and only by the writes of the organisation's
  # secrets.
  defp lock_organisation_secrets(organisation_id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "apiary:organisation_secrets:" <> organisation_id
    ])

    :ok
  end

  # A write to one secret, at the level the secret is at: the secret read again under
  # `FOR UPDATE` at that level, with its values, then asked of. The keys of a model
  # provider are written only as the keys of that provider (`provider: provider`, asked of
  # as `provider_verdict/1`), at the level the provider's row links them at, and not found
  # otherwise; any other secret only otherwise, at the level the caller's secret is at, in
  # the scope's workspace or organisation.
  defp write_secret(%Scope{} = scope, %Secret{} = secret, opts, fun) do
    case Keyword.get(opts, :provider) do
      %Connection{} = provider -> write_keys(scope, secret.id, provider, fun)
      nil -> write_plain(scope, secret, fun, Keyword.get(opts, :release, false))
    end
  end

  # A change of an organisation's secret that can put a variable back in force, or set one
  # aside (`release`: its name, its lock, its deletion), takes the organisation's
  # workspaces, and lets go their runs that wait for a variable it gives back.
  defp write_plain(scope, %Secret{workspace_id: nil, id: id}, fun, release) do
    if Usage.provider_keys?(id),
      do: {:error, :not_found},
      else:
        write_organisation(
          scope,
          if(release, do: :release, else: :edition),
          fn scope, _organisation ->
            locked_secret(scope, organisation_secrets(scope), id, fun)
          end
        )
  end

  defp write_plain(scope, %Secret{id: id}, fun, _release) do
    if Usage.provider_keys?(id),
      do: {:error, :not_found},
      else: write_workspace_secret(scope, id, fun)
  end

  # The keys of `provider`, the secret `id` that its row, read in the scope's organisation,
  # links: at the organisation's level, in the write of the organisation's secrets; at a
  # workspace's, in `write_workspace_keys/4`.
  defp write_keys(scope, id, provider, fun) do
    with true <- is_binary(id) and linked_keys(scope, provider) == id,
         {:ok, level} <- keys_level(scope, id) do
      case level do
        nil ->
          write_organisation(scope, :provider, fn scope, _organisation ->
            locked_secret(scope, organisation_secrets(scope), id, fun)
          end)

        workspace_id ->
          write_workspace_keys(scope, id, workspace_id, fun)
      end
    else
      _not_linked -> {:error, :not_found}
    end
  end

  # The workspace of the secret `id` of the scope's organisation, nil for a secret of the
  # organisation; read without a lock, as a secret never moves to another level.
  defp keys_level(%Scope{organisation: %Organisation{id: organisation_id}}, id) do
    case Repo.one(
           from s in Secret,
             where: s.id == ^id and s.organisation_id == ^organisation_id,
             select: {s.workspace_id}
         ) do
      {workspace_id} -> {:ok, workspace_id}
      nil -> {:error, :not_found}
    end
  end

  # A write to a model provider's keys kept as a workspace's secret, in one transaction:
  # the organisation `FOR SHARE`, the membership read again under its locks,
  # `provider_verdict/1`, then the secret's row `FOR UPDATE` in its workspace. It takes no
  # workspace row: `Apiary.Connections` holds the provider's row, and a write of a model
  # choice holds a workspace's row before it takes a provider's (docs/access.md). The
  # secret has its values, so its workspace's data key exists, and no write here makes
  # one.
  defp write_workspace_keys(scope, id, workspace_id, fun) do
    Repo.transact(fn ->
      :ok = Access.lock_places(scope)
      scope = Access.reload(scope, lock: :share)

      with :ok <- provider_verdict(scope) do
        locked_secret(
          scope,
          from(s in Secret,
            where: s.organisation_id == ^scope.organisation.id and s.workspace_id == ^workspace_id
          ),
          id,
          fun
        )
      end
    end)
  end

  # The secret `id` among `query`, read again `FOR UPDATE` with its values, then `fun`.
  defp locked_secret(scope, query, id, fun) do
    case Repo.one(from s in query, where: s.id == ^id, lock: "FOR UPDATE") do
      %Secret{} = current ->
        fun.(scope, Repo.preload(current, [:package_source, values: values_query()]))

      nil ->
        {:error, :not_found}
    end
  end

  defp write_workspace_secret(scope, id, fun) do
    write(scope, fn scope, _workspace ->
      with %Secret{} = current <-
             Repo.one(
               from s in secrets(scope),
                 where: s.id == ^id,
                 lock: "FOR UPDATE"
             ),
           current = Repo.preload(current, [:package_source, values: values_query()]),
           :ok <- Access.check(scope, :"secret.write", current) do
        fun.(scope, current)
      else
        nil -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  defp touch(scope, %Secret{} = secret) do
    secret
    |> Ecto.Changeset.change(updated_by_id: scope.user.id)
    |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now())
    |> Repo.update()
  end

  # The secret as the caller sees it after a write: with its values, without their
  # ciphertext.
  defp reload({:ok, %Secret{id: id}}) do
    {:ok,
     Repo.one!(
       from s in Secret,
         where: s.id == ^id,
         preload: [:package_source, values: ^values_query()]
     )}
  end

  defp reload({:error, %Ecto.Changeset{} = changeset}), do: {:error, scrub(changeset)}
  defp reload(other), do: other

  # A changeset handed back to a caller keeps no plaintext: not in its params, under a
  # string or an atom key, nor in its changes. Nor does it keep a sealed value: no `nonce`
  # and no `ciphertext`, neither the row's, read again, in its data, nor one encrypted
  # before the database refused the row, in its changes; a page keeps the changeset.
  # The values under a new secret's changeset are scrubbed too, and the `values` the
  # form sent dropped from its params.
  defp scrub(%Ecto.Changeset{} = changeset) do
    params = changeset.params && Map.drop(changeset.params, ["value", :value, "values", :values])

    changes =
      case Map.drop(changeset.changes, [:value, :nonce, :ciphertext]) do
        %{values: values} = changes when is_list(values) ->
          %{changes | values: Enum.map(values, &scrub/1)}

        changes ->
          changes
      end

    %{changeset | params: params, changes: changes, data: unsealed(changeset.data)}
  end

  defp unsealed(%Value{} = value), do: %{value | nonce: nil, ciphertext: nil}

  defp unsealed(%Secret{values: values} = secret) when is_list(values),
    do: %{secret | values: Enum.map(values, &unsealed/1)}

  defp unsealed(data), do: data

  defp fetch_value(%Secret{values: values}, value_id) do
    case Enum.find(values, &(&1.value_id == value_id)) do
      %Value{} = value -> {:ok, Repo.reload!(value)}
      nil -> {:error, :not_found}
    end
  end

  defp valid(%Ecto.Changeset{valid?: true}), do: :ok
  defp valid(%Ecto.Changeset{} = changeset), do: {:error, changeset}

  # A new secret's two changesets: the secret's, with the value's errors on it, so a form
  # shows every error at once.
  defp valid(%Ecto.Changeset{} = secret, %Ecto.Changeset{} = value) do
    if secret.valid? and value.valid? do
      :ok
    else
      errors = Enum.filter(value.errors, fn {field, _} -> field in [:value, :value_id] end)
      {:error, %{secret | errors: secret.errors ++ errors, valid?: false}}
    end
  end

  defp copy_errors(changeset, from, field, as) do
    Enum.reduce(Keyword.get_values(from.errors, field), %{changeset | valid?: false}, fn
      {message, opts}, acc -> Ecto.Changeset.add_error(acc, as, message, opts)
    end)
  end

  defp put_if(map, nil, _key), do: map
  defp put_if(map, value, key), do: Map.put(map, key, value)

  ## Encryption

  defp insert_value(scope, secret, changeset, hint?) do
    changeset =
      changeset
      |> Ecto.Changeset.change(
        organisation_id: secret.organisation_id,
        workspace_id: secret.workspace_id,
        secret_id: secret.id,
        created_by_id: scope.user.id
      )

    encrypt_and_write(scope, secret, changeset, :insert, hint?)
  end

  @doc """
  next_key_id/1 is the value id `key-<n>` that a model provider's next key gets: the number
  after the last one the secret gave (`secrets.last_key_number`), so a number is never
  given twice, even after the key that had it is deleted. The counter is the only thing
  that gives a number, and it moves in one UPDATE, in the transaction that adds the key,
  under the row lock of the provider's write. `create_provider_keys/4` sets it to the
  highest `key-<n>` of the keys the secret starts with.
  """
  @spec next_key_id(Secret.t()) :: String.t()
  # shortcut: a direct `add_value/4` or `rename_value/5` call with `provider:` and a value_id
  # key-<n> above the counter can collide with a later auto key. A later auto key's add then
  # fails on the unique index, the counter rolls back with it, and no code repairs the
  # counter. Without `provider:` a key secret is not found, and `Apiary.Connections`
  # refuses a given name of that form.
  # Replace when a path lets a person give a key a name key-<n>.
  def next_key_id(%Secret{id: id}) do
    {1, [number]} =
      Repo.update_all(
        from(s in Secret,
          where: s.id == ^id,
          select: s.last_key_number,
          update: [inc: [last_key_number: 1]]
        ),
        []
      )

    "key-#{number}"
  end

  # Whether the values written under `opts` keep a hint (`Apiary.Secrets.Value.hint/1`):
  # the keys of a model provider whose keys are not sign-ins. A sign-in's value is a JSON
  # document with the refresh token in it, an ordinary secret's value is a secret that
  # nothing else shows a part of, and neither keeps a hint. `create_provider_keys/4` has
  # `hint: false` for a new provider whose keys are sign-ins.
  defp hint?(opts) do
    case Keyword.get(opts, :provider) do
      %Connection{} = provider -> not Login.provider?(provider)
      :new -> Keyword.get(opts, :hint, true)
      _other -> false
    end
  end

  # Encrypts the changeset's plaintext under the data key of the secret's level, bound to
  # the value id it will have, takes the plaintext out of the changeset, and writes the
  # row, with the time its value was set (`value_set_at`) and, when `hint?`, the hint of
  # the plaintext: a value written over another replaces its hint, and a value too short
  # for one clears it.
  defp encrypt_and_write(scope, secret, changeset, how, hint?) do
    plaintext = Ecto.Changeset.get_change(changeset, :value)
    value_id = Ecto.Changeset.get_field(changeset, :value_id)

    with {:ok, key_field, key} <- data_key(secret) do
      aad = value_aad(secret, value_id)
      {nonce, ciphertext} = Cipher.encrypt(key, aad, plaintext)

      changeset
      |> Ecto.Changeset.delete_change(:value)
      |> Ecto.Changeset.change(
        [
          nonce: nonce,
          ciphertext: ciphertext,
          value_set_at: DateTime.utc_now(),
          updated_by_id: scope.user.id
        ] ++ key_field ++ if(hint?, do: [hint: Value.hint(plaintext)], else: [])
      )
      |> then(fn changeset ->
        case how do
          :insert -> Repo.insert(changeset)
          :update -> Repo.update(changeset)
        end
      end)
      |> case do
        {:ok, row} -> {:ok, %{row | value: nil}}
        {:error, changeset} -> {:error, changeset}
      end
    end
  end

  # A value decrypted under the value id it has and encrypted again under `value_id`,
  # without leaving this function.
  defp reencrypt(scope, secret, %Value{} = value, value_id) do
    changeset =
      Value.value_id_changeset(Ecto.Changeset.change(value, value_id: value_id), :required)

    with :ok <- valid(changeset),
         %Value{} = row <- Repo.reload!(value),
         {:ok, key} <- unwrap(key_of(row)),
         {:ok, plaintext} <- decrypt_row(key, secret, row) do
      # Bound to the value id the row will be stored with, as the changeset has it.
      aad = value_aad(secret, Ecto.Changeset.get_field(changeset, :value_id))
      {nonce, ciphertext} = Cipher.encrypt(key, aad, plaintext)

      changeset
      |> Ecto.Changeset.change(nonce: nonce, ciphertext: ciphertext, updated_by_id: scope.user.id)
      |> Repo.update()
    end
  end

  # The data key a value's row names: its organisation's, or its workspace's.
  defp key_of(%Value{organisation_data_key_id: id}) when not is_nil(id),
    do: Repo.get!(OrganisationDataKey, id)

  defp key_of(%Value{data_key_id: id}), do: Repo.get!(DataKey, id)

  defp decrypt_row(key, secret, %Value{} = row) do
    aad = value_aad(secret, row.value_id)

    case Cipher.decrypt(key, aad, row.nonce, row.ciphertext) do
      {:ok, plaintext} ->
        {:ok, plaintext}

      :error ->
        unavailable(secret.organisation_id, secret.workspace_id, secret.public_id, row.value_id)
        {:error, :key_unavailable}
    end
  end

  # The associated data of a value of `secret`: v1 at a workspace, v2 at an organisation
  # (`Apiary.Secrets.Cipher`).
  defp value_aad(%Secret{} = secret, value_id),
    do: value_aad(secret.organisation_id, secret.workspace_id, secret.public_id, value_id)

  defp value_aad(organisation_id, nil, secret_id, value_id),
    do: Cipher.organisation_value_aad(organisation_id, secret_id, value_id)

  defp value_aad(_organisation_id, workspace_id, secret_id, value_id),
    do: Cipher.value_aad(workspace_id, secret_id, value_id)

  # The data key of the secret's level, made with its first secret: the field of the
  # value's row that names it, and the key unwrapped.
  #
  # A workspace's: inside the write, which holds the workspace's row, so two writes never
  # both make one.
  #
  # An organisation's: inside the write, which holds the organisation's advisory lock, so
  # two writes do not both get here first; and should one ever, the unique index on
  # `organisation_id` keeps one key, `ON CONFLICT DO NOTHING` leaves the other's, and the
  # read after it takes whichever is there.
  defp data_key(%Secret{workspace_id: nil, organisation_id: organisation_id}) do
    with {:ok, id, key} <- organisation_key(organisation_id),
         do: {:ok, [organisation_data_key_id: id], key}
  end

  defp data_key(%Secret{workspace_id: workspace_id, organisation_id: organisation_id}) do
    data_key =
      Repo.one(from k in DataKey, where: k.workspace_id == ^workspace_id) ||
        new_data_key(organisation_id, workspace_id)

    case unwrap(data_key) do
      {:ok, key} -> {:ok, [data_key_id: data_key.id], key}
      {:error, _reason} -> {:error, :key_unavailable}
    end
  end

  defp new_data_key(organisation_id, workspace_id) do
    {key_id, wrapping_key} = KeyDerivation.key(:values)
    aad = Cipher.data_key_aad(organisation_id, workspace_id)

    Repo.insert!(%DataKey{
      organisation_id: organisation_id,
      workspace_id: workspace_id,
      wrapped_key: Cipher.wrap(wrapping_key, Cipher.new_data_key(), aad),
      wrapping_key_id: key_id
    })
  end

  @doc false
  # organisation_key/1 is the data key of the organisation `organisation_id`, made when it
  # has none: `{:ok, id, key}`, its row's id and the key unwrapped, or
  # `{:error, :key_unavailable}`, which the log says. A secret of the organisation is
  # encrypted under it, and so are the keys that an adapter stores for a connection of the
  # organisation (`Apiary.Adapters.ConnectionSecrets`), the only caller elsewhere.
  @spec organisation_key(Ecto.UUID.t()) ::
          {:ok, Ecto.UUID.t(), Cipher.key()} | {:error, :key_unavailable}
  def organisation_key(organisation_id) do
    data_key =
      organisation_data_key(organisation_id) || new_organisation_data_key(organisation_id)

    with {:ok, key} <- unwrap(data_key), do: {:ok, data_key.id, key}
  end

  defp organisation_data_key(organisation_id),
    do: Repo.one(from k in OrganisationDataKey, where: k.organisation_id == ^organisation_id)

  defp new_organisation_data_key(organisation_id) do
    {key_id, wrapping_key} = KeyDerivation.key(:values)
    aad = Cipher.organisation_data_key_aad(organisation_id)

    Repo.insert!(
      %OrganisationDataKey{
        organisation_id: organisation_id,
        wrapped_key: Cipher.wrap(wrapping_key, Cipher.new_data_key(), aad),
        wrapping_key_id: key_id
      },
      on_conflict: :nothing,
      conflict_target: [:organisation_id]
    )

    organisation_data_key(organisation_id)
  end

  defp unwrap(%DataKey{} = data_key) do
    aad = Cipher.data_key_aad(data_key.organisation_id, data_key.workspace_id)
    unwrap(data_key, aad, "a workspace's", data_key.workspace_id)
  end

  defp unwrap(%OrganisationDataKey{} = data_key) do
    aad = Cipher.organisation_data_key_aad(data_key.organisation_id)
    unwrap(data_key, aad, "an organisation's", nil)
  end

  defp unwrap(data_key, aad, whose, workspace_id) do
    with {:ok, wrapping_key} <- KeyDerivation.key(:values, data_key.wrapping_key_id),
         {:ok, key} <- Cipher.unwrap(wrapping_key, data_key.wrapped_key, aad) do
      {:ok, key}
    else
      :error ->
        Logger.error(
          "#{whose} data key cannot be unwrapped key_id=#{data_key.wrapping_key_id}: " <>
            "APIARY_ENCRYPTION_SECRET is not the key it was wrapped under",
          LogMetadata.metadata(data_key.organisation_id, workspace_id)
        )

        {:error, :key_unavailable}
    end
  end

  # The holder's target, read in the scope's workspace: nil for the workspace.
  defp target(_scope, :workspace), do: {:ok, nil}

  defp target(%Scope{workspace: %Workspace{id: workspace_id}} = scope, %Target{id: id}) do
    case Repo.one(
           from t in Target,
             where:
               t.id == ^id and t.workspace_id == ^workspace_id and
                 t.organisation_id == ^scope.organisation.id
         ) do
      %Target{} = target -> {:ok, target}
      nil -> {:error, :not_found}
    end
  end

  defp target(_scope, _holder), do: {:error, :not_found}
end

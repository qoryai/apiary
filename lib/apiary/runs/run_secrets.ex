defmodule Apiary.Runs.RunSecrets do
  # With the features `factory` and `secrets`: the stored secrets a run receives
  # (`run_secrets`), one row per secret in force for the run's target at its claim
  # (`Apiary.Variables.for_run_with_secrets/2`, `Apiary.Secrets.run_secrets/3`), written
  # once in the claim's transaction (`Apiary.Dispatches.Handover`) and never changed. A
  # change of a secret, of its hosts, or its deletion after the claim changes no live
  # run's run configuration.
  #
  #   * `position`, from 1: the secrets with hosts, then those without, each in the order
  #     of their names, compared in lower case, then of their ids.
  #   * `kind` `:credential`, a secret with hosts: a host credential of the run
  #     configuration named `secret-<position>`, which says nothing of the secret, with
  #     its `apply` item, the hosts, the scheme with its `username` or `header`, and the
  #     paths, if any; its `placeholder`, the secret's name, a variable the run's sessions
  #     get with a value that is no credential; and `steps` `"read"` for a secret marked
  #     reads only, nil otherwise.
  #   * `kind` `:session`, a secret without hosts: `name` is the secret's name, which the
  #     run configuration lists in `session_secrets`. A walled run gives its value to the
  #     agent's and the setup containers under that name.
  #   * `secret_id`: the secret's row id, nil once the secret is deleted.
  #   * `target_id`: the target the claim read the secret for, nil for a run without one.
  #     The secrets request reads the secret in that target's chain alone.
  #   * `fingerprint`: the SHA-256 of the nonce and the ciphertext the secret's value had
  #     at the claim. The secrets request seals the value only while it has that
  #     fingerprint (`Apiary.Runs.SecretsRequest`). No row has a value.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Apiary.Integrations.ApplyTemplates
  alias Apiary.{Repo, Secrets}
  alias Apiary.Runs.Run
  alias Apiary.Secrets.PackageSource

  @typedoc "A stored secret of a run."
  @type t :: %__MODULE__{}

  @typedoc "A secret with hosts as a run configuration lists it, with its stored row."
  @type entry :: %{
          name: String.t(),
          entry: Jason.OrderedObject.t(),
          hosts: [String.t()],
          row: t
        }

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "run_secrets" do
    field :position, :integer
    field :kind, Ecto.Enum, values: [:credential, :session]
    field :name, :string
    field :secret_id, :binary_id
    field :target_id, :binary_id
    field :fingerprint, :binary
    field :apply, {:array, :map}
    field :placeholder, :string
    field :steps, :string

    belongs_to :run, Apiary.Runs.Run
  end

  @doc false
  # form/2 is the stored secrets of a run of `place`, its organisation, workspace and
  # target, not yet stored, from `secrets`, those in force for it
  # (`Apiary.Variables.for_run_with_secrets/2`), read under the claim's locks
  # (`Apiary.Secrets.run_secrets/3`). `[]` for none.
  @spec form(map, [map]) :: [t]
  def form(place, secrets) do
    %{hosts: hosts, session: session} = Secrets.run_secrets(place, secrets, lock: true)

    Enum.map(hosts, &{:credential, &1})
    |> Enum.concat(Enum.map(session, &{:session, &1}))
    |> Enum.with_index(1)
    |> Enum.map(fn {{kind, secret}, position} ->
      %{row(kind, secret, position) | target_id: Map.get(place, :target_id)}
    end)
  end

  defp row(:credential, %{source: %PackageSource{} = source} = secret, position) do
    %__MODULE__{
      position: position,
      kind: :credential,
      name: "secret-#{position}",
      secret_id: secret.secret_id,
      fingerprint: secret.fingerprint,
      apply: [item(source)],
      placeholder: secret.name,
      steps: if(source.reads_only, do: "read")
    }
  end

  defp row(:session, secret, position) do
    %__MODULE__{
      position: position,
      kind: :session,
      name: secret.name,
      secret_id: secret.secret_id,
      fingerprint: secret.fingerprint
    }
  end

  defp item(%PackageSource{} = source) do
    %{"hosts" => source.hosts, "scheme" => Atom.to_string(source.scheme)}
    |> put("paths", source.paths)
    |> put("username", source.username)
    |> put("header", source.header)
  end

  defp put(item, _member, nil), do: item
  defp put(item, member, value), do: Map.put(item, member, value)

  @doc false
  # credentials/1 is the rows of `rows` that go as host credentials.
  @spec credentials([t]) :: [t]
  def credentials(rows), do: Enum.filter(rows, &(&1.kind == :credential))

  @doc false
  # session_names/1 is the names of the rows of `rows` that go as session secrets, in
  # their order.
  @spec session_names([t]) :: [String.t()]
  def session_names(rows), do: for(%__MODULE__{kind: :session, name: name} <- rows, do: name)

  @doc false
  # insert_all!/2 stores `rows`, which `form/2` formed, for the registered `run`, inside
  # the claim's transaction.
  @spec insert_all!([t], Run.t()) :: :ok
  def insert_all!(rows, %Run{id: run_id}),
    do: Enum.each(rows, &Repo.insert!(%{&1 | run_id: run_id}))

  @doc false
  # rows/1 is the stored secrets of `run` (a run, or a map with its `id`), in their order.
  # `[]` for none.
  @spec rows(map | nil) :: [t]
  def rows(%{id: run_id}) when is_binary(run_id),
    do: Repo.all(from p in __MODULE__, where: p.run_id == ^run_id, order_by: [asc: p.position])

  def rows(_run), do: []

  @doc false
  # entries/1 is the host credentials of `rows`, a run's stored secrets, in their order,
  # each as the run's run configuration lists it: `%{name:, entry:, hosts:, row:}`, the
  # entry a host credential of the Forager contract (`name`, `apply`, `placeholders`, and
  # `steps` `read` for a secret marked reads only), the hosts of its apply items, and the
  # stored row.
  @spec entries([t]) :: [entry]
  def entries(rows) when is_list(rows) do
    for %__MODULE__{kind: :credential} = row <- rows do
      %{
        name: row.name,
        entry:
          Jason.OrderedObject.new(
            [
              {"name", row.name},
              {"apply", Enum.map(row.apply, &ApplyTemplates.ordered/1)},
              {"placeholders", [row.placeholder]}
            ] ++ if(row.steps, do: [{"steps", row.steps}], else: [])
          ),
        hosts: ApplyTemplates.hosts(row.apply),
        row: row
      }
    end
  end
end

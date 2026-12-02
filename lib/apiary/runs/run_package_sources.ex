defmodule Apiary.Runs.RunPackageSources do
  # With the features `factory` and `secrets`: the package sources of a run
  # (`run_package_sources`), one row per secret its workspace had marked as a package
  # source at the run's claim (`Apiary.Secrets.PackageSource`), written once in the
  # claim's transaction (`Apiary.Dispatches.Handover`) and never changed. A mark, a change
  # of its hosts or paths, or an unmark after the claim changes no live run's run
  # configuration.
  #
  #   * `position`, from 1, and `name`, `package-<position>`: the secrets in the order of
  #     their names, compared in lower case, then of their ids. The run configuration
  #     lists each entry under its name (`Apiary.Policy.ComposedConfiguration`), which
  #     says nothing of the secret.
  #   * `secret_id`: the secret's row id, nil once the secret is deleted.
  #   * `fingerprint`: the SHA-256 of the nonce and the ciphertext the secret's value had
  #     at the claim (`Apiary.Secrets.claim_package_sources/1`). The secrets request seals
  #     the value only while it has that fingerprint (`Apiary.Runs.SecretsRequest`). No
  #     row has a value.
  #   * `apply`: the one apply item of the entry, as the run configuration has it: the
  #     hosts, the scheme with its `username` or `header`, and the paths.
  #
  # `entries/1` reads them back as host credentials of the Forager contract with `steps`
  # `read` and no `purpose`: the gateway sets the value for the run's sessions, as a work
  # credential's, and on a GET or HEAD of the run's steps to the entry's hosts and paths.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Apiary.Integrations.ApplyTemplates
  alias Apiary.{Repo, Secrets}
  alias Apiary.Runs.Run
  alias Apiary.Secrets.PackageSource

  @typedoc "A package source of a run."
  @type t :: %__MODULE__{}

  @typedoc "A package source as a run configuration lists it, with its stored row."
  @type entry :: %{
          name: String.t(),
          entry: Jason.OrderedObject.t(),
          hosts: [String.t()],
          row: t
        }

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "run_package_sources" do
    field :position, :integer
    field :name, :string
    field :secret_id, :binary_id
    field :fingerprint, :binary
    field :apply, {:array, :map}

    belongs_to :run, Apiary.Runs.Run
  end

  @doc false
  # form/1 is the package sources of a run of the workspace `workspace_id` of the
  # organisation `organisation_id`, not yet stored: one per marked secret, in the order of
  # the secrets' names, read under the claim's locks
  # (`Apiary.Secrets.claim_package_sources/1`). `[]` for a workspace with none.
  @spec form(%{organisation_id: Ecto.UUID.t(), workspace_id: Ecto.UUID.t()}) :: [t]
  def form(%{organisation_id: _organisation_id, workspace_id: _workspace_id} = place) do
    place
    |> Secrets.claim_package_sources()
    |> Enum.with_index(1)
    |> Enum.map(fn {%{secret_id: secret_id, source: source, fingerprint: fingerprint}, position} ->
      %__MODULE__{
        position: position,
        name: "package-#{position}",
        secret_id: secret_id,
        fingerprint: fingerprint,
        apply: [item(source)]
      }
    end)
  end

  defp item(%PackageSource{} = source) do
    %{"hosts" => source.hosts, "scheme" => Atom.to_string(source.scheme), "paths" => source.paths}
    |> put("username", source.username)
    |> put("header", source.header)
  end

  defp put(item, _member, nil), do: item
  defp put(item, member, value), do: Map.put(item, member, value)

  @doc false
  # insert_all!/2 stores `rows`, which `form/1` formed, for the registered `run`, inside
  # the claim's transaction.
  @spec insert_all!([t], Run.t()) :: :ok
  def insert_all!(rows, %Run{id: run_id}),
    do: Enum.each(rows, &Repo.insert!(%{&1 | run_id: run_id}))

  @doc false
  # entries/1 is the package sources of `run` (a run, or a map with its `id`), in their
  # order, each as the run's run configuration lists it: `%{name:, entry:, hosts:, row:}`,
  # the entry a host credential of the Forager contract (`name`, `steps` `read`, `apply`),
  # the hosts of its apply items, and the stored row. `[]` for none.
  @spec entries(map | nil) :: [entry]
  def entries(%{id: run_id}) when is_binary(run_id) do
    from(p in __MODULE__, where: p.run_id == ^run_id, order_by: [asc: p.position])
    |> Repo.all()
    |> Enum.map(fn %__MODULE__{} = row ->
      %{
        name: row.name,
        entry:
          Jason.OrderedObject.new([
            {"name", row.name},
            {"steps", "read"},
            {"apply", Enum.map(row.apply, &ApplyTemplates.ordered/1)}
          ]),
        hosts: ApplyTemplates.hosts(row.apply),
        row: row
      }
    end)
  end

  def entries(_run), do: []
end

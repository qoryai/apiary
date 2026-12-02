defmodule Apiary.Secrets.PackageSource do
  @moduledoc """
  A stored secret marked as a package source: where and how a gateway sets the secret's
  one value on the requests of a run's steps, so that a step can install packages from a
  private source. One row per marked secret (`secret_package_sources`), deleted with the
  secret. Changed only through `Apiary.Secrets`.

  - `hosts`: 1 to 16 hosts, each a lower-case DNS name whose last label starts with a
    letter, or an address `a.b.c.d`, at most 253 characters. A host is trimmed and written
    in lower case, and a host given twice is kept once.
  - `paths`: 1 to 32 paths of those hosts, each from `/`, whole or up to a final `*`, with
    no `?`, `#`, `{`, `}` or space. A path given twice is kept once.
  - `scheme`: `:bearer`, `:basic` or `:header`, how the value is set.
  - `username`: with `:basic` alone, the user name the value is the password of.
  - `header`: with `:header` alone, the header the value is set in, one a service may set
    a secret in (`Apiary.Kinds.Headers`).

  The row has no value. The rules are those of a host credential's `apply` item in
  Forager's run configuration (`run-configuration.schema.json`), so a run configuration
  with the entry passes that schema.
  """
  use Ecto.Schema
  use Gettext, backend: ApiaryWeb.Gettext
  import Ecto.Changeset

  alias Apiary.Kinds.Headers
  alias Apiary.Policy.Grammar

  @typedoc "A stored secret's package source."
  @type t :: %__MODULE__{}

  @hosts_max 16
  @paths_max 32
  @host_max 253
  # A DNS name as the contract's `credential_host` has it: its last label starts with a
  # letter.
  @name ~r/\A([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z]([a-z0-9-]{0,61}[a-z0-9])?\z/
  @username ~r/\A[^:\s]+\z/u

  @primary_key false
  @foreign_key_type :binary_id
  schema "secret_package_sources" do
    belongs_to :secret, Apiary.Secrets.Secret, primary_key: true
    field :hosts, {:array, :string}
    field :paths, {:array, :string}
    field :scheme, Ecto.Enum, values: [:bearer, :basic, :header]
    field :username, :string
    field :header, :string

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The fields that say where and how the value is set."
  @spec fields() :: [atom]
  def fields, do: [:hosts, :paths, :scheme, :username, :header]

  @doc """
  The changeset of a package source's hosts, paths and sign-in. `attrs` has `hosts` and
  `paths`, each a list of strings, `scheme`, and `username` or `header` as the scheme
  takes it; a `username` without `:basic` and a `header` without `:header` are dropped.
  Its errors are on `hosts`, `paths`, `scheme`, `username` and `header`.
  """
  @spec changeset(t, map) :: Ecto.Changeset.t()
  def changeset(%__MODULE__{} = source, attrs) do
    source
    |> cast(attrs, fields(), empty_values: [nil])
    |> update_change(:hosts, &listed(&1, fn host -> String.downcase(host) end))
    |> update_change(:paths, &listed(&1, fn path -> path end))
    |> update_change(:username, &blank_to_nil/1)
    |> update_change(:header, &blank_to_nil/1)
    |> validate_required([:scheme])
    |> validate_list(:hosts, @hosts_max, &host?/1,
      none: dgettext_noop("errors", "Add at least one host."),
      wrong:
        dgettext_noop(
          "errors",
          "Write a host name, such as npm.example.com, with no https:// or path."
        )
    )
    |> validate_list(:paths, @paths_max, &path?/1,
      none: dgettext_noop("errors", "Add at least one path."),
      wrong: dgettext_noop("errors", "Write each path from /, such as /npm/*.")
    )
    |> validate_sign_in(:username, :basic, &username?/1, username_message())
    |> validate_sign_in(:header, :header, &header?/1, header_message())
    |> check_constraint(:hosts, name: :secret_package_sources_hosts_check)
    |> check_constraint(:paths, name: :secret_package_sources_paths_check)
    |> check_constraint(:scheme, name: :secret_package_sources_scheme_check)
  end

  defp username_message, do: dgettext_noop("errors", "Write the user name.")
  defp header_message, do: dgettext_noop("errors", "Write the header name.")

  # Each entry trimmed, an empty one left out, and each kept once, in the order given.
  defp listed(entries, write) when is_list(entries) do
    entries
    |> Enum.map(&(&1 |> String.trim() |> write.()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  # A list of 1 to `max` entries that each pass `valid?`.
  defp validate_list(changeset, field, max, valid?, messages) do
    case get_field(changeset, field) do
      entries when entries in [nil, []] ->
        add_error(changeset, field, messages[:none])

      entries ->
        if Enum.all?(entries, valid?),
          do: validate_length(changeset, field, max: max),
          else: add_error(changeset, field, messages[:wrong])
    end
  end

  # The member that goes with `scheme` alone: required and valid with it, nil without.
  defp validate_sign_in(changeset, field, scheme, valid?, message) do
    cond do
      get_field(changeset, :scheme) != scheme -> put_change(changeset, field, nil)
      valid?.(get_field(changeset, field)) -> changeset
      true -> add_error(changeset, field, message)
    end
  end

  # An exact host of the policy's grammar that the contract's `credential_host` takes too:
  # a name whose last label starts with a letter, or an address `a.b.c.d`.
  defp host?(host) do
    byte_size(host) <= @host_max and Grammar.exact_host?(host) and
      (Regex.match?(@name, host) or Grammar.canonical_address?(host))
  end

  # A path of the policy's grammar with no brace: the contract reads a segment written
  # `{}` as any one segment, and refuses every other brace.
  defp path?(path), do: Grammar.path?(path) and not String.contains?(path, ["{", "}"])

  defp username?(username), do: is_binary(username) and Regex.match?(@username, username)

  # A header a service may set a secret in. Forager reads an underscore as a dash, so the
  # name is checked both ways.
  defp header?(header) when is_binary(header),
    do: not Headers.refused?(header) and not Headers.refused?(String.replace(header, "_", "-"))

  defp header?(_header), do: false
end

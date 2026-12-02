defmodule Apiary.Kinds.ServiceDefinition do
  @moduledoc """
  ServiceDefinition checks a service definition: the one source of a service's hosts, the
  paths its value is set on, how the value is sent (`auth`) and the secrets it needs
  (`declares`). A built-in definition (`Apiary.Kinds.Services`) and a workspace's
  definition (`Apiary.Connections.ServiceDefinition`) are checked alike.

  A definition is valid when it passes `priv/schemas/service-definition.schema.json`,
  whose `auth` Qory Apiary defines: its `scheme`, `header` and `username` are the members of
  the Forager contract's `auth.schema.json` (vendored under `priv/contract/`), with a
  username of at most 128 characters, and `secret` and `username_secret` are ids of
  secrets Qory Apiary stores for the definition, `secret` required; and whose hosts,
  paths, declared ids and names take the grammar the contract gives a runtime's
  declarations, and the rules the schema cannot say, each with its code,
  `placeholder_conflict` the contract's and the others Qory Apiary's:

    * every declared id is unique, and `auth.secret` and `auth.username_secret` are
      declared ids (`declaration_unknown`);
    * no host is a refused name, such as `localhost` (`connection_host_invalid`);
    * `auth.header` is not a header `Apiary.Kinds.Headers` refuses
      (`connection_header_reserved`);
    * no declaration's `name` is a variable a placeholder may not take
      (`placeholder_conflict`), and no two declarations name the same variable.

  `validate/1` answers the definition as given, or every problem found, each a code and
  where.
  """

  alias Apiary.Kinds.{Bounds, CanonicalJSON, Headers, Hosts, Placeholders, Schema}

  @typedoc "A problem with a definition: a code, and the member it is about."
  @type problem :: {atom, String.t()}

  @doc """
  validate/1 checks the decoded definition `definition`: `{:ok, definition}`, or
  `{:error, problems}`, `definition_invalid` for what the schema refuses, a list or an
  object larger than it allows among them.
  """
  @spec validate(term) :: {:ok, map} | {:error, [problem]}
  def validate(definition) do
    with :ok <- schema(definition),
         [] <- problems(definition) do
      {:ok, definition}
    else
      problems when is_list(problems) -> {:error, problems}
      {:error, problems} -> {:error, problems}
    end
  end

  @doc "encode/1 is a valid definition's canonical JSON, the bytes stored and digested."
  @spec encode(map) :: String.t()
  def encode(definition), do: CanonicalJSON.encode!(definition)

  @doc "digest/1 is the lowercase hexadecimal SHA-256 of a definition's canonical JSON."
  @spec digest(map) :: String.t()
  def digest(definition), do: definition |> encode() |> CanonicalJSON.sha256()

  defp schema(definition) do
    case Schema.validate(definition, root(), bounds()) do
      :ok -> :ok
      {:error, _errors} -> {:error, [{:definition_invalid, ""}]}
    end
  end

  @schema ["schemas", "service-definition.schema.json"]

  @doc false
  def root, do: Schema.file!(@schema)

  @auth "https://qory.dev/contracts/forager/v1/auth.schema.json"

  # The limits the schema gives every list and object (`Apiary.Kinds.Bounds.from_schema/2`),
  # with the Forager contract's `auth.schema.json` its `auth` refers to: lists of at most
  # 32 entries and objects of at most 8 members. A definition over them is refused before
  # the schema is applied. The contract's auth takes any member at its root, which Bounds
  # cannot bound; the definition's `auth` takes only the members it names, so the root is
  # read closed. Read once and kept in `:persistent_term`.
  @doc false
  def bounds do
    key = {__MODULE__, :bounds}

    case :persistent_term.get(key, nil) do
      nil ->
        auth = Map.put(read!(["contract", "auth.schema.json"]), "additionalProperties", false)
        limits = Bounds.from_schema(read!(@schema), %{@auth => auth})
        :persistent_term.put(key, limits)
        limits

      limits ->
        limits
    end
  end

  defp read!(path),
    do: Application.app_dir(:apiary, ["priv" | path]) |> File.read!() |> Jason.decode!()

  defp problems(%{"declares" => declares, "auth" => auth, "hosts" => hosts}) do
    ids = Enum.map(declares, & &1["id"])
    names = Enum.flat_map(declares, &List.wrap(&1["name"]))

    Enum.concat([
      if(ids == Enum.uniq(ids), do: [], else: [{:declaration_unknown, "declares"}]),
      for(
        key <- ~w(secret username_secret),
        id = auth[key],
        id not in ids,
        do: {:declaration_unknown, "auth." <> key}
      ),
      for(host <- hosts, Hosts.refused_name?(host), do: {:connection_host_invalid, host}),
      for(
        header <- List.wrap(auth["header"]),
        Headers.refused?(header),
        do: {:connection_header_reserved, header}
      ),
      for(name <- Placeholders.conflicts(names), do: {:placeholder_conflict, name}),
      if(names == Enum.uniq(names), do: [], else: [{:placeholder_conflict, "declares"}])
    ])
  end
end

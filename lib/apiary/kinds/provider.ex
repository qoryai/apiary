defmodule Apiary.Kinds.Provider do
  @moduledoc """
  Provider is one model provider of the catalogue (`Apiary.Kinds.Providers`): a data
  description of the integrations contract whose one role is `model_provider`, read by
  `Apiary.Integrations.Description.parse/1`.

  Its fields are the role's members, named as the contract names them, with the JSON
  values as JSON maps with string keys: `apis`, the APIs the provider serves, each with
  its `format`, its `endpoint` (a URL, or `%{"setting" => name}` for the address a setting
  has), its `auth`, as the Forager contract's `auth.schema.json` has it, and, when the
  description lists them, its `key_prefixes`; and `models`, each with `id`, `title` and,
  when the description lists them, `effort`; and `limit_windows`, the windows of the
  provider's limits that a key's Use up to percentage applies to, such as `five_hour` and
  `seven_day`, `[]` when the role has none. `vendor` is the description's `vendor`, the
  company that runs the model API, such as `OpenAI`, nil when the description has none,
  and `product` the description's `product`, the vendor's product that a person signs in
  with, such as `ChatGPT`, nil when it has none. An API may also have `runtimes`, `paths`,
  `oauth_refresh` and `oauth_device` (the addresses of the device sign-in, allowed with
  `oauth_refresh` alone), kept as the description has them. `egress_hosts` is the
  description's top-level list, `[]` when it has none. `description` is the description as
  `parse/1` returns it, and `sha256` the SHA-256 of the file's bytes, in lower-case hex,
  which a provider connection records.

  An **address setting** is a setting that the `endpoint` of an API or an entry of
  `egress_hosts` names (`%{"setting" => name}`): its value is an address a run reaches,
  which `Apiary.Kinds.Endpoint` checks wherever it is saved.
  """

  alias Apiary.Integrations.Description
  alias Apiary.Kinds.Endpoint

  # The most models a description has, and the longest model title.
  @models_max 200
  @title_max 128

  # The most a run's key row takes of the paths of an API in its `api`, so it stays within the
  # 8192 octets of `run_model_keys_api_check` with the largest endpoint, auth, key prefixes
  # and limit windows the contract allows. The stored text is UTF-8, so the bounds count
  # octets, not characters (a character is up to 4): each path at most 256 octets, and the
  # paths of one API together at most 3072 octets as the stored JSON text has them, each
  # with its quotes and escapes (`Jason.encode!/1`, as the database writes them) and 2 more
  # for its comma and space.
  @path_max 256
  @paths_max 3_072

  @enforce_keys [:name, :title, :description]
  defstruct name: nil,
            title: nil,
            vendor: nil,
            product: nil,
            description: nil,
            sha256: nil,
            apis: [],
            models: [],
            limit_windows: [],
            egress_hosts: []

  @typedoc """
  One API of a provider: `format`, `endpoint`, `auth` and, when the description lists
  them, `key_prefixes`, with string keys, as the description has them.
  """
  @type api :: %{String.t() => term}

  @typedoc "A model provider of the catalogue."
  @type t :: %__MODULE__{
          name: String.t(),
          title: String.t(),
          vendor: String.t() | nil,
          product: String.t() | nil,
          description: Description.t(),
          sha256: String.t() | nil,
          apis: [api],
          models: [map],
          limit_windows: [String.t()],
          egress_hosts: [String.t() | %{String.t() => String.t()}]
        }

  @doc """
  load!/1 is the provider the data description at `path` describes. It raises when
  `parse/1` refuses the file, when the description has a `program_version` or a role
  other than `model_provider`, when its `name` differs from the file's name without
  `.json`, when two of its APIs have the same `format`, when the URL endpoint of an API
  or the `default` of an address setting breaks the rule of `Apiary.Kinds.Endpoint`, or
  when it has more than 200 models or a model title of more than 128 characters, or when
  the `paths` of an API take more than 256 octets each or 3,072 octets together (as the
  stored JSON text has them, with quotes, escapes, comma and space).
  `Apiary.Kinds.Providers` calls it when the application is compiled, so a description
  that fails stops the compile.
  """
  @spec load!(Path.t()) :: t
  def load!(path) do
    file = Path.basename(path, ".json")
    bytes = File.read!(path)

    case Description.parse(bytes) do
      {:ok, %Description{name: ^file, program_version: nil, roles: ["model_provider"]} = read} ->
        provider = %{from(read) | sha256: sha256(bytes)}

        case {formats_repeated(provider), addresses_refused(provider), models_refused(provider),
              paths_refused(provider)} do
          {[], [], [], []} ->
            provider

          {[], [], [], refused} ->
            raise ArgumentError,
                  "#{path} has paths past #{@path_max} octets each, or #{@paths_max} " <>
                    "octets together for one API: " <> inspect(refused)

          {[], [], refused, _paths} ->
            raise ArgumentError,
                  "#{path} has more than #{@models_max} models, or a model title longer " <>
                    "than #{@title_max} characters: " <>
                    inspect(refused)

          {[], refused, _models, _paths} ->
            raise ArgumentError,
                  "#{path} has an address that Apiary.Kinds.Endpoint refuses: " <>
                    inspect(refused)

          {repeated, _addresses, _models, _paths} ->
            raise ArgumentError,
                  "#{path} has more than one API of the format #{inspect(repeated)}"
        end

      {:ok, %Description{} = read} ->
        raise ArgumentError,
              "#{path} is not a data description of one model provider named #{file}: " <>
                "name #{inspect(read.name)}, program_version " <>
                "#{inspect(read.program_version)}, roles #{inspect(read.roles)}"

      {:error, reason} ->
        raise ArgumentError, "#{path} is refused: #{inspect(reason)}"
    end
  end

  @doc """
  address_settings/1 is the names of `provider`'s address settings, in the order the
  description first names them.
  """
  @spec address_settings(t) :: [String.t()]
  def address_settings(%__MODULE__{apis: apis, egress_hosts: egress_hosts}) do
    endpoints = Enum.map(apis, & &1["endpoint"])
    for(%{"setting" => name} <- endpoints ++ egress_hosts, do: name) |> Enum.uniq()
  end

  @doc """
  setting_default/2 is the `default` the description gives the setting `name`:
  `{:ok, default}`, or `:error` for a setting with none.
  """
  @spec setting_default(t, String.t()) :: {:ok, term} | :error
  def setting_default(%__MODULE__{description: %Description{document: document}}, name) do
    case get_in(document, ["settings", "properties", name]) do
      %{"default" => default} -> {:ok, default}
      _none -> :error
    end
  end

  # The formats that more than one API of the provider has, in the order of the APIs.
  defp formats_repeated(%__MODULE__{apis: apis}) do
    formats = Enum.map(apis, & &1["format"])
    Enum.uniq(formats -- Enum.uniq(formats))
  end

  @device_urls ~w(usercode_url poll_url verification_url redirect_uri)

  @doc """
  addresses_refused/1 is every URL endpoint, every `oauth_refresh` URL, every address of an
  `oauth_device` and every default of an address setting of `provider` that the endpoint
  rule of `Apiary.Kinds.Endpoint` does not accept, each with the reason. `load!/1` calls it.
  It is public so that a test can check the addresses of a provider it builds in memory:
  `load!/1` reads a file, so a test cannot make one with addresses that the rule refuses.
  """
  @spec addresses_refused(t) :: [{term, Endpoint.refusal()}]
  def addresses_refused(%__MODULE__{} = provider) do
    endpoint = for %{"endpoint" => address} <- provider.apis, is_binary(address), do: address

    defaults =
      for name <- address_settings(provider),
          {:ok, default} <- [setting_default(provider, name)],
          do: default

    refresh = for %{"oauth_refresh" => %{"url" => url}} <- provider.apis, do: url

    device =
      for %{"oauth_device" => %{} = addresses} <- provider.apis,
          name <- @device_urls,
          do: addresses[name]

    for address <- Enum.uniq(endpoint ++ refresh ++ device ++ defaults),
        {:error, refusal} <- [Endpoint.check(address)],
        do: {address, refusal}
  end

  # At most 200 models, so a run's `provider_models` stays within 256 with its chosen
  # models; each title 1 to 128 characters.
  defp models_refused(%__MODULE__{models: models}) do
    count = if length(models) > @models_max, do: [{:models, length(models)}], else: []
    count ++ for(%{"title" => t} <- models, String.length(t) > @title_max, do: {:title, t})
  end

  # The APIs whose `paths` are too long, by `format`: a path past `@path_max` octets, or
  # all of one API's together past `@paths_max`.
  defp paths_refused(%__MODULE__{apis: apis}) do
    for %{"format" => format, "paths" => paths} <- apis,
        Enum.any?(paths, &(byte_size(&1) > @path_max)) or
          paths |> Enum.map(&(byte_size(Jason.encode!(&1)) + 2)) |> Enum.sum() > @paths_max,
        do: format
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  defp from(%Description{document: document} = description) do
    role = get_in(document, ["roles", "model_provider"])

    %__MODULE__{
      name: description.name,
      title: description.title,
      vendor: Map.get(document, "vendor"),
      product: Map.get(document, "product"),
      description: description,
      apis: Map.fetch!(role, "apis"),
      models: Map.fetch!(role, "models"),
      limit_windows: Map.get(role, "limit_windows", []),
      egress_hosts: Map.get(document, "egress_hosts", [])
    }
  end
end

defmodule Apiary.Kinds.Runtime do
  @moduledoc """
  Runtime is one runtime of the catalogue (`Apiary.Kinds.Runtimes`): its fields named as
  the contract's `runtimes.json` names them, the declarations (`declares`) and groups as
  JSON maps with string keys. `model` is the runtime's `model` member as a JSON map, or
  nil for a runtime without one; its `formats` are the model API formats the runtime
  sends. `egress_hosts` is the exact hosts a run of the runtime needs to reach, `[]` for
  none. `sources` is where its session events come from: `output`, `hooks` or both.

  Three fields are read out of `model`, empty for a runtime without them:

    * `model_keys`, its `keys`: the variables the runtime reads a model key from, each
      `%{"format" => format, "auth" => auth, "variable" => name}`, `auth` as the
      contract's `auth.schema.json` has it, with `"oauth" => true` for an OAuth token;
    * `effort_values`, the `values` of its `effort.run`: the effort values the runtime
      accepts for a run;
    * `endpoint_variable`, the `variable` of its `endpoint`: where the runtime reads the
      base URL of its model API from, or nil.

  `read!/1` makes one from a runtime of the contract's `runtimes.json`.
  """
  alias Apiary.Contract.MustUnderstand

  @contract Path.join([__DIR__, "..", "..", "..", "priv", "contract"])
  @api_format Path.join(@contract, "api-format.schema.json")
  @auth Path.join(@contract, "auth.schema.json")
  @external_resource @api_format
  @external_resource @auth

  # The closed lists of the contract: the model API formats and the auth schemes.
  @formats @api_format |> File.read!() |> Jason.decode!() |> Map.fetch!("enum")
  @schemes @auth |> File.read!() |> Jason.decode!() |> get_in(["properties", "scheme", "enum"])

  # The members of an auth that Qory Apiary reads (`Apiary.Kinds.Providers.api/2`).
  @auth_reads ~w(scheme header oauth)

  # The members of a runtime that Qory Apiary reads, as a runtime's `must_understand` names
  # them: a runtime connection's About page shows `reserves`, `denies` and
  # `credential_files`. `one_of` and the members of `model` other than these are kept or
  # left out, but nothing reads them.
  @reads [["name"], ["title"]] ++
           Enum.flat_map(~w(reserves denies credential_files), &[[&1], [&1, :index]]) ++
           Enum.map(
             [[], [:index], [:index, "name"], [:index, "hosts"], [:index, "hosts", :index]],
             &["declares" | &1]
           ) ++
           Enum.map(
             [
               [],
               ["formats"],
               ["formats", :index],
               ["keys"],
               ["keys", :index],
               ["keys", :index, "format"],
               ["keys", :index, "auth"],
               ["keys", :index, "variable"],
               ["effort"],
               ["effort", "run"],
               ["effort", "run", "values"],
               ["effort", "run", "values", :index],
               ["endpoint"],
               ["endpoint", "variable"]
             ],
             &["model" | &1]
           ) ++
           Enum.map(@auth_reads, &["model", "keys", :index, "auth", &1]) ++
           [["egress_hosts"], ["egress_hosts", :index], ["sources"], ["sources", :index]]

  @enforce_keys [:name, :title]
  defstruct name: nil,
            title: nil,
            reserves: [],
            denies: [],
            credential_files: [],
            declares: [],
            one_of: [],
            model: nil,
            model_keys: [],
            effort_values: [],
            endpoint_variable: nil,
            egress_hosts: [],
            sources: []

  @typedoc "A runtime of the catalogue."
  @type t :: %__MODULE__{
          name: String.t(),
          title: String.t(),
          reserves: [String.t()],
          denies: [String.t()],
          credential_files: [String.t()],
          declares: [map],
          one_of: [map],
          model: map | nil,
          model_keys: [%{String.t() => String.t() | map}],
          effort_values: [String.t()],
          endpoint_variable: String.t() | nil,
          egress_hosts: [String.t()],
          sources: [String.t()]
        }

  @doc """
  read!/1 is the runtime that `runtime`, one runtime of `runtimes.json` as decoded, says.
  It ignores a member that it does not read. It raises an `ArgumentError`, which stops
  the compile, for:

    * a `must_understand`, of the runtime or of an `auth`, that lists a member Qory Apiary
      does not read, or that breaks the contract's bounds;
    * a `scheme` of an `auth`, in `declares` or in `model.keys`, or a `format`, in
      `model.formats` or `model.keys`, that the contract's closed lists do not have;
    * a `model` without a list of `formats`, or a model key without `format`, `auth` and
      `variable`;
    * a member that Forager always writes, such as `reserves`, missing.
  """
  @spec read!(map) :: t
  def read!(%{"name" => name} = runtime) do
    model = model!(runtime)
    keys = Enum.map(get_in(model || %{}, ["keys"]) || [], &key!(&1, name))
    declares = Map.fetch!(runtime, "declares")

    for %{"auth" => auth} <- declares, do: auth!(auth, [["scheme"]], name)
    understood!(runtime, @reads, name)

    %__MODULE__{
      name: name,
      title: Map.fetch!(runtime, "title"),
      reserves: Map.fetch!(runtime, "reserves"),
      denies: Map.fetch!(runtime, "denies"),
      credential_files: Map.fetch!(runtime, "credential_files"),
      declares: declares,
      one_of: Map.fetch!(runtime, "one_of"),
      model: model,
      model_keys: keys,
      effort_values: get_in(model || %{}, ["effort", "run", "values"]) || [],
      endpoint_variable: get_in(model || %{}, ["endpoint", "variable"]),
      egress_hosts: Map.fetch!(runtime, "egress_hosts"),
      sources: Map.fetch!(runtime, "sources")
    }
  end

  defp model!(runtime) do
    case Map.get(runtime, "model") do
      nil ->
        nil

      %{"formats" => formats} = model when is_list(formats) ->
        for format <- formats, do: format!(format, runtime["name"])
        model

      _other ->
        raise ArgumentError, "the runtime #{runtime["name"]} has a model without formats"
    end
  end

  defp key!(%{"format" => format, "auth" => %{} = auth, "variable" => variable}, name)
       when is_binary(variable) do
    format!(format, name)
    auth!(auth, Enum.map(@auth_reads, &[&1]), name)
    %{"format" => format, "auth" => auth, "variable" => variable}
  end

  defp key!(_key, name),
    do:
      raise(
        ArgumentError,
        "the runtime #{name} has a model key without format, auth and variable"
      )

  defp format!(format, _name) when format in @formats, do: format

  defp format!(format, name),
    do: raise(ArgumentError, "the runtime #{name} has the unknown format #{inspect(format)}")

  # A declaration's auth is read for its scheme alone: a runtime connection offers none of
  # the runtime's declarations.
  defp auth!(%{"scheme" => scheme} = auth, reads, name) when scheme in @schemes,
    do: understood!(auth, reads, name)

  defp auth!(auth, _reads, name),
    do:
      raise(
        ArgumentError,
        "the runtime #{name} has the unknown scheme #{inspect(auth["scheme"])}"
      )

  defp understood!(object, reads, name) do
    if MustUnderstand.check(Map.get(object, "must_understand", :absent), reads) == :error,
      do:
        raise(
          ArgumentError,
          "the runtime #{name} lists in must_understand a member that Qory Apiary does " <>
            "not read: #{inspect(object["must_understand"])}"
        )
  end
end

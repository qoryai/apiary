defmodule Apiary.Kinds.Schema do
  @moduledoc """
  Schema builds and keeps the JSON Schemas the kinds are validated against with JSV: an
  integration's `description.json` (the integrations contract's `description.schema.json`,
  vendored under `priv/contract/integration/`), a service definition
  (`priv/schemas/service-definition.schema.json`), and an integration's settings schema.
  Every schema is given `Apiary.Kinds.Pattern.end_only/1` first, so its patterns read `$`
  as the contracts do. A schema from a file is built once and kept in `:persistent_term`.
  Nothing is fetched over the network. A reference outside the file resolves, by its URL,
  to one of four vendored files: the Forager contract's `auth.schema.json`, which a
  description's `model_provider` role refers to, and its `api-format.schema.json`, which
  that role refers to, both under `priv/contract/`; and the integrations contract's
  `definitions.schema.json`, under `priv/contract/integration/`, which the description's
  schema refers to, and `description.schema.json`, which `definitions.schema.json` refers
  to. JSON Schema's meta-schemas, which JSV embeds, and schemas of loaded modules resolve
  through JSV's local resolvers, and no other reference resolves. A settings schema
  reaches no module it names: `Apiary.Kinds.SettingsResolver` answers its `jsv:`
  references first.
  """

  @behaviour JSV.Resolver

  alias Apiary.Kinds.{Bounds, Pattern}

  @forager_contract "https://qory.dev/contracts/forager/v1/"
  @vendored ~w(api-format.schema.json auth.schema.json)
  @integration_contract "https://qory.dev/contracts/integration/v1/"
  @integration_vendored ~w(changes.schema.json definitions.schema.json description.schema.json)

  @doc """
  build/2 builds `schema`, a decoded JSON Schema: `{:ok, root}`, or `{:error, reason}` for
  one JSV cannot build, such as a pattern PCRE does not take.

  It is built with `atoms: false`, whatever `opts` say: a cast that makes atoms, such as
  `"jsv-cast": ["Elixir.JSV.Cast", "string_to_atom"]` or `"aprops"`, is left out, so a
  schema from an untrusted input can make no atom, which the runtime never frees.
  """
  @spec build(map, keyword) :: {:ok, JSV.Root.t()} | {:error, term}
  def build(schema, opts \\ []) when is_map(schema) do
    opts = [formats: true] |> Keyword.merge(opts) |> Keyword.put(:atoms, false)
    {:ok, JSV.build!(Pattern.end_only(schema), opts)}
  rescue
    error -> {:error, error}
  end

  @doc """
  file!/2 is the root built from the JSON Schema file at `path` under the application's
  `priv`, after `adjust`, a function of the decoded schema; built once for each `path` and
  `adjust`, and kept.
  """
  @spec file!([String.t()], (map -> map)) :: JSV.Root.t()
  def file!(path, adjust \\ & &1) when is_list(path) do
    key = {__MODULE__, path, adjust}

    case :persistent_term.get(key, nil) do
      nil ->
        {:ok, root} =
          Application.app_dir(:apiary, ["priv" | path])
          |> File.read!()
          |> Jason.decode!()
          |> adjust.()
          |> build(resolver: __MODULE__)

        :persistent_term.put(key, root)
        root

      root ->
        root
    end
  end

  @doc """
  validate/3 validates the decoded JSON `value` against `root`, once `value` is within
  `limits` (`Apiary.Kinds.Bounds.within?/2`): `:ok`, or `{:error, summary}`, for a log
  and not for a page. A value outside the limits is never given to JSV:
  `%{valid: false, limits: limits}`, the limits as a map. A refusal by the schema is
  `summary/1` of JSV's error. JSV validates with `cast: false`: the value is checked, and
  no cast the schema names is called on it.
  """
  @spec validate(term, JSV.Root.t(), Bounds.limits()) :: :ok | {:error, map}
  def validate(value, root, limits) do
    if Bounds.within?(value, limits) do
      case JSV.validate(value, root, cast: false) do
        {:ok, _value} -> :ok
        {:error, %JSV.ValidationError{} = error} -> {:error, summary(error)}
      end
    else
      {:error, %{valid: false, limits: Map.new(limits)}}
    end
  end

  @doc """
  valid?/2 is whether the decoded JSON `value` is valid against `root`, validated by JSV
  with `cast: false` as `validate/3` validates it, with JSV's errors neither summed up
  nor returned. A value is given to JSV whatever its size: the caller bounds it
  first (`Apiary.Kinds.Bounds.within?/2`).
  """
  @spec valid?(term, JSV.Root.t()) :: boolean
  def valid?(value, root), do: match?({:ok, _value}, JSV.validate(value, root, cast: false))

  @summarised 8
  # The keywords whose value is data, not a schema: their members are left as they are.
  @data_keywords ~w(const enum default examples)

  @doc """
  summary/1 is JSV's `error` summed up for a log: `%{valid: false, count: count,
  errors: errors}`, where `count` is the number of errors JSV gave and `errors` the first
  #{@summarised} of them, each its keyword, `kind`, and where in the value it is,
  `instanceLocation`, as `JSV.normalize_error/1` writes it.

  An error is not normalised: JSV gives an error for every entry and member it refuses,
  and the normalising of one error also normalises every error nested in it, so its cost
  grows with the value.
  """
  @spec summary(JSV.ValidationError.t()) :: map
  def summary(%JSV.ValidationError{errors: errors}) do
    %{
      valid: false,
      count: length(errors),
      errors:
        for %JSV.Validator.Error{kind: kind, data_path: path} <- Enum.take(errors, @summarised) do
          %{kind: kind, instanceLocation: JSV.ErrorFormatter.format_data_path(path)}
        end
    }
  end

  @doc """
  code_point_lengths/1 is `schema`, a decoded JSON Schema, with each object that has an
  integer `minLength` or `maxLength` given the bounds as a pattern instead,
  `^[\\s\\S]{min,max}$`, which PCRE in UTF mode counts in code points:
  `%{"allOf" => [rest, %{"pattern" => ...}]}`. A contract counts code points, as JSON
  Schema does, and so does JSV since 0.26.2, so the pattern accepts the same texts as
  JSV's two keywords: a text of 2002 code points written as 1001 letters with a
  combining accent fails a `maxLength` of 2000 either way. Both keywords and the pattern
  apply to strings only, so nothing else changes. The members of `const`, `enum`,
  `default` and `examples` are data and stay as they are. Give it to `file!/2` as the
  schema's `adjust`.
  """
  @spec code_point_lengths(term) :: term
  def code_point_lengths(schema) when is_map(schema) do
    schema =
      Map.new(schema, fn
        {keyword, value} when keyword in @data_keywords -> {keyword, value}
        {keyword, value} -> {keyword, code_point_lengths(value)}
      end)

    case Map.split(schema, ["minLength", "maxLength"]) do
      {bounds, rest} when bounds != %{} ->
        min = Map.get(bounds, "minLength", 0)
        max = Map.get(bounds, "maxLength")

        if is_integer(min) and (is_integer(max) or is_nil(max)),
          do: %{"allOf" => [rest, %{"pattern" => "^[\\s\\S]{#{min},#{max}}$"}]},
          else: schema

      _none ->
        schema
    end
  end

  def code_point_lengths(list) when is_list(list), do: Enum.map(list, &code_point_lengths/1)
  def code_point_lengths(other), do: other

  # A file of ours that refers to Forager's contract or to the integrations contract's
  # definitions gets the vendored copy, whose patterns are read as the contract reads
  # them, like those of the file that refers to it.
  @impl JSV.Resolver
  def resolve(@forager_contract <> file, _opts) when file in @vendored,
    do: vendored(["contract", file])

  def resolve(@integration_contract <> file, _opts) when file in @integration_vendored,
    do: vendored(["contract", "integration", file])

  def resolve(url, _opts), do: {:error, {:not_vendored, url}}

  defp vendored(path) do
    with {:ok, body} <- File.read(Application.app_dir(:apiary, ["priv" | path])),
         {:ok, schema} <- Jason.decode(body),
         do: {:ok, Pattern.end_only(schema)}
  end
end

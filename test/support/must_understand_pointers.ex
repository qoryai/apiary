defmodule Apiary.MustUnderstandPointers do
  @moduledoc """
  Test support for the readers of `must_understand` (`Apiary.Contract.MustUnderstand`):
  the pointers that a vendored schema's root `must_understand` allows, the pointers a
  reader reads, written the same way, and a document with only the members a reader
  reads.
  """

  alias Apiary.Contract.MustUnderstand

  @index "(?:0|[1-9][0-9]*)"

  @doc """
  The pointers that the root `must_understand` of the schema at `path` allows, each as
  its pattern writes it, with `#` for a list index and `*` for any member name. A
  pattern alternative that allows any pointer below a member, such as
  `/settings(?:/…)*`, is written with `/**` after the member.
  """
  def schema(path) do
    pattern =
      path
      |> File.read!()
      |> Jason.decode!()
      |> root_pattern()

    "^(?:" <> body = pattern
    ")$" = String.slice(body, -2, 2)

    body
    |> String.slice(0..-3//1)
    |> String.replace(@index, "#")
    |> String.replace("(?:/(?:[^/~]|~[01])*)*", "/**")
    |> String.replace("(?:[^/~]|~[01])+", "*")
    |> String.split("|")
    |> MapSet.new()
  end

  defp root_pattern(
         %{"properties" => %{"must_understand" => %{"$ref" => "#/$defs/" <> name}}} = s
       ),
       do: s["$defs"][name]["items"]["pattern"]

  defp root_pattern(%{"properties" => %{"must_understand" => must_understand}}),
    do: must_understand["items"]["pattern"]

  @doc "The reader's pointers, written as `schema/1` writes a schema's."
  def reads(reads), do: MapSet.new(reads, &MustUnderstand.write(&1, "#"))

  @doc """
  Whether each of the reader's pointers is one that the schema allows: equal to one of
  its pointers, or below a member whose pointers it allows at any depth.
  """
  def subset?(reads, schema) do
    below =
      for pointer <- schema,
          String.ends_with?(pointer, "/**"),
          do: String.trim_trailing(pointer, "**")

    Enum.all?(reads(reads), fn pointer ->
      pointer in schema or Enum.any?(below, &String.starts_with?(pointer, &1))
    end)
  end

  @doc "`document` with only the members whose pointers are among `reads`, at any depth."
  def defined(document, reads), do: keep(document, [], reads)

  defp keep(%{} = map, at, reads) do
    for {name, value} <- map, (at ++ [name]) in reads, into: %{} do
      {name, keep(value, at ++ [name], reads)}
    end
  end

  defp keep(list, at, reads) when is_list(list) do
    if (at ++ [:index]) in reads, do: Enum.map(list, &keep(&1, at ++ [:index], reads)), else: list
  end

  defp keep(value, _at, _reads), do: value
end

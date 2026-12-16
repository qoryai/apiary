defmodule ApiaryWeb.Contract.DocumentsCheck do
  @moduledoc false

  # The rules of a run's documents that `documents.schema.json` cannot state and that
  # `Documents.Check()` of qoryai/integrations (`contracts/run.go`) states in Go, which
  # Qory Apiary cannot call. `check/1` reports the first one that the documents break,
  # with the message of the Go function, in the same order:
  #
  #   1. no two entries of `deliver` have the same `type`;
  #   2. no two entries of `read_targets` have the same `collection`, and none has the
  #      `collection` of `target`;
  #   3. no two entries of `change_requests` with a `ref` have the same `collection` and
  #      `ref`, and no entry without a `ref` has the `collection` and `write_path` of an
  #      earlier entry without one or of any entry with one;
  #   4. no two entries of the `destinations` of `inputs` have the same `id`.
  #
  # Call it after the schema has accepted the documents: it reads only the members that the
  # schema defines, and a document the schema refuses has no defined answer here.
  #
  # The claim calls it on a run's documents before it keeps them
  # (`Apiary.Dispatches.Handover`).

  @doc """
  check/1 is `:ok` for the decoded run `documents` (a map with string keys), or
  `{:error, message}` with the message of `Documents.Check()` for the first rule they break.
  """
  @spec check(map) :: :ok | {:error, String.t()}
  def check(documents) when is_map(documents) do
    with :ok <- deliver_types(documents["deliver"]),
         :ok <- read_targets(documents["target"], documents["read_targets"]),
         :ok <- change_requests(documents["change_requests"]) do
      destination_ids(documents["inputs"])
    end
  end

  defp deliver_types(entries) do
    entries
    |> List.wrap()
    |> Enum.map(&member(&1, "type"))
    |> first_repeat()
    |> case do
      :none ->
        :ok

      {:repeat, type} ->
        {:error, "List each deliver type once: #{quote_string(type)} appears twice."}
    end
  end

  defp read_targets(target, entries) do
    main = target && member(target, "collection")

    entries
    |> List.wrap()
    |> Enum.map(&member(&1, "collection"))
    |> Enum.with_index()
    |> Enum.reduce_while(MapSet.new(), fn {collection, index}, seen ->
      cond do
        main != nil and collection == main ->
          {:halt,
           {:error,
            "Remove the collection #{quote_string(collection)} from read_targets " <>
              "(index #{index}): target has it."}}

        collection in seen ->
          {:halt,
           {:error,
            "List each collection of read_targets once: " <>
              "#{quote_string(collection)} appears twice."}}

        true ->
          {:cont, MapSet.put(seen, collection)}
      end
    end)
    |> case do
      {:error, _message} = error -> error
      _seen -> :ok
    end
  end

  # The entries with a `ref` first, keyed by `collection` and `ref`, then those without
  # one, places that have no change request yet, keyed by `collection` and `write_path`
  # against every entry before them in that order, as Go reads them.
  defp change_requests(entries) do
    {with_ref, places} =
      entries |> List.wrap() |> Enum.split_with(&(member(&1, "ref") != ""))

    with :ok <- refs_once(with_ref) do
      places_once(with_ref, places)
    end
  end

  defp refs_once(entries) do
    entries
    |> Enum.map(&{member(&1, "collection"), member(&1, "ref")})
    |> first_repeat()
    |> case do
      :none ->
        :ok

      {:repeat, {collection, ref}} ->
        {:error,
         "List each change request once: collection #{quote_string(collection)} and ref " <>
           "#{quote_string(ref)} appear twice."}
    end
  end

  defp places_once(with_ref, places) do
    place = &{member(&1, "collection"), member(&1, "write_path")}
    seen = MapSet.new(with_ref, place)

    Enum.reduce_while(places, seen, fn entry, seen ->
      {collection, path} = key = place.(entry)

      if key in seen,
        do:
          {:halt,
           {:error,
            "List each place of change_requests once: collection " <>
              "#{quote_string(collection)} and write_path #{quote_string(path)} appear twice."}},
        else: {:cont, MapSet.put(seen, key)}
    end)
    |> case do
      {:error, _message} = error -> error
      _seen -> :ok
    end
  end

  # Inputs that are not an object, or have no destinations, have no id to check: the
  # schema does not accept them, or the step has no destinations. Go checks no id either when it
  # cannot decode the destinations: a list with an entry that is not an object or null, or
  # with an id that is not a string or null.
  defp destination_ids(%{"destinations" => destinations}) when is_list(destinations) do
    if Enum.all?(destinations, &decodable_destination?/1) do
      destinations
      |> Enum.map(&member(&1, "id"))
      |> first_repeat()
      |> case do
        :none ->
          :ok

        {:repeat, id} ->
          {:error, "List each destination once: #{quote_string(id)} appears twice."}
      end
    else
      :ok
    end
  end

  defp destination_ids(_inputs), do: :ok

  defp decodable_destination?(nil), do: true
  defp decodable_destination?(%{} = entry), do: is_binary(entry["id"]) or entry["id"] == nil
  defp decodable_destination?(_entry), do: false

  # The member `key` of an entry as Go decodes it into a string field: "" when the entry
  # or the member is null or absent.
  defp member(entry, key) do
    case entry do
      %{^key => value} when value != nil -> value
      _ -> ""
    end
  end

  # `{:repeat, value}` for the first value, in the order of the list, that an earlier entry
  # already has, or `:none`.
  defp first_repeat(values) do
    Enum.reduce_while(values, MapSet.new(), fn value, seen ->
      if value in seen, do: {:halt, {:repeat, value}}, else: {:cont, MapSet.put(seen, value)}
    end)
    |> case do
      {:repeat, _value} = repeat -> repeat
      _seen -> :none
    end
  end

  # Go's `%q` (`strconv.Quote`): the string in double quotes; `\` and `"` escaped with a
  # backslash; `\a \b \f \n \r \t \v` for those controls; `\xNN` for any other character
  # below U+0020 and U+007F; `\uNNNN` or `\UNNNNNNNN`, in lower case, for any other
  # character that Go's `unicode.IsPrint` refuses. IsPrint is true for a letter, mark,
  # number, punctuation or symbol, and for U+0020 alone; `printable?/1` tests the first four.
  # shortcut: the categories are those of this Erlang/OTP release, not of Go's Unicode
  # version, so a character that only one of them has assigned is written differently;
  # replace it when a collection ref or a type may hold such a character. A decoded JSON
  # string has no invalid UTF-8, so Go's `\xNN` for an invalid byte is not needed.
  defp quote_string(value) when is_binary(value) do
    escaped = for <<char::utf8 <- value>>, into: "", do: escape(char)
    ~s("#{escaped}")
  end

  defp escape(?\\), do: "\\\\"
  defp escape(?"), do: "\\\""
  defp escape(7), do: "\\a"
  defp escape(8), do: "\\b"
  defp escape(12), do: "\\f"
  defp escape(?\n), do: "\\n"
  defp escape(?\r), do: "\\r"
  defp escape(?\t), do: "\\t"
  defp escape(11), do: "\\v"
  defp escape(char) when char < 0x20 or char == 0x7F, do: "\\x" <> hex(char, 2)
  defp escape(?\s), do: " "

  defp escape(char) do
    cond do
      printable?(char) -> <<char::utf8>>
      char < 0x10000 -> "\\u" <> hex(char, 4)
      true -> "\\U" <> hex(char, 8)
    end
  end

  defp printable?(char), do: Regex.match?(~r/\A[\p{L}\p{M}\p{N}\p{P}\p{S}]\z/u, <<char::utf8>>)

  defp hex(code, width),
    do: code |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(width, "0")
end

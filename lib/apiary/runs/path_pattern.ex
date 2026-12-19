defmodule Apiary.Runs.PathPattern do
  @moduledoc """
  The pattern of a path a run reached, as the Network access pages list a host's paths:
  each id in it replaced by `{name}`, the name the segment before it in the singular, so
  the requests to one resource with different ids read as one pattern.
  `/repos/acme/shop/pulls/41` is `/repos/acme/shop/pulls/{pull}`.

  A segment is an id when it is all digits, a UUID, a hex string of 7 or more characters,
  or a prefixed id: letters, `_`, then letters and digits with a digit among them
  (`rn_6fvqdn2y`). An id with no word before it, first or right after another id, is
  `{id}`. Worked out when a page is read; nothing of it is stored.
  """

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  @hex ~r/\A[0-9a-f]{7,}\z/i
  @prefixed ~r/\A[a-z]+_[a-z0-9]*[0-9][a-z0-9]*\z/i

  @doc """
  most/0 is how many paths of a host a page reads, those with the most attempts, to make
  its patterns from.
  """
  @spec most() :: pos_integer
  def most, do: 500

  @doc "of/1 is the pattern of `path`."
  @spec of(String.t()) :: String.t()
  def of(path) when is_binary(path) do
    {segments, _before} =
      path
      |> String.split("/")
      |> Enum.map_reduce(nil, fn segment, before ->
        if id?(segment),
          do: {"{" <> name(before) <> "}", nil},
          else: {segment, segment}
      end)

    Enum.join(segments, "/")
  end

  @doc """
  group/1 is the patterns of `paths`, `[{path, count}]`, each with the sum of the counts of
  its paths: the highest count first, then by pattern. Paths left empty have no pattern.
  """
  @spec group([{String.t(), non_neg_integer}]) :: [{String.t(), non_neg_integer}]
  def group(paths) do
    paths
    |> Enum.reject(fn {path, _count} -> path in [nil, ""] end)
    |> Enum.group_by(fn {path, _count} -> of(path) end, fn {_path, count} -> count end)
    |> Enum.map(fn {pattern, counts} -> {pattern, Enum.sum(counts)} end)
    |> Enum.sort_by(fn {pattern, count} -> {-count, pattern} end)
  end

  @doc "id?/1 is whether a path segment is an id."
  @spec id?(String.t()) :: boolean
  def id?(""), do: false

  def id?(segment) do
    all_digits?(segment) or Regex.match?(@uuid, segment) or Regex.match?(@hex, segment) or
      Regex.match?(@prefixed, segment)
  end

  defp all_digits?(segment), do: segment |> String.to_charlist() |> Enum.all?(&(&1 in ?0..?9))

  defp name(nil), do: "id"
  defp name(""), do: "id"
  defp name(word), do: singular(word)

  # English plurals as REST paths spell them: `repositories`, `statuses`, `caches`,
  # `branches`, `pulls`.
  defp singular(word) do
    cond do
      String.ends_with?(word, "ies") and byte_size(word) > 3 ->
        String.replace_suffix(word, "ies", "y")

      String.ends_with?(word, "tuses") ->
        String.replace_suffix(word, "es", "")

      String.ends_with?(word, "aches") ->
        String.replace_suffix(word, "s", "")

      Enum.any?(~w(sses xes ches shes), &String.ends_with?(word, &1)) ->
        String.replace_suffix(word, "es", "")

      String.ends_with?(word, "s") and not String.ends_with?(word, "ss") ->
        String.replace_suffix(word, "s", "")

      true ->
        word
    end
  end
end

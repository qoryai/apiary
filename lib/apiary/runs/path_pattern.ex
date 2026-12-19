defmodule Apiary.Runs.PathPattern do
  @moduledoc """
  The pattern of a path a run reached, as the Network access pages list a host's paths:
  each id in it replaced by `{name}`, the name the segment before it in the singular, so
  the requests to one resource with different ids read as one pattern.
  `/v1/runs/4f4d5746-95d1-4104-82a9-f4faa2c3a542/artifacts` is `/v1/runs/{run}/artifacts`.

  A segment is an id in the forms recorded paths have: all digits (a pull request of
  GitHub's API, `/repos/acme/shop/pulls/41`), a UUID (a run of the run API), a prefixed
  id, letters, `_`, then letters and digits with a digit among them (an artifact version,
  `av_t4ps1xf3r0s65ebs`), a hex string of 16 or more characters (a registry's names,
  `a2821c4abc332987`) or a digest (`sha256:` and its hex). An id with no word before it,
  first or right after another id, is `{id}`. Worked out when a page is read; nothing of
  it is stored.

  A rule made from a pattern names its `rule_path/1`, and the paths of a pattern are
  found in the record by its `sql_regex/1`.
  """

  alias Apiary.Policy.Grammar

  @digits ~r/\A[0-9]+\z/
  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  @hex ~r/\A[0-9a-f]{16,}\z/i
  @digest ~r/\A[a-z0-9]+:[0-9a-f]{32,}\z/i
  @prefixed ~r/\A[a-z]+_[a-z0-9]*[0-9][a-z0-9]*\z/i

  # The same forms in PostgreSQL's regular expressions, matched case-sensitively, so each
  # range names both cases.
  @sql_id "(?:[0-9]+" <>
            "|[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}" <>
            "|[A-Za-z]+_[A-Za-z0-9]*[0-9][A-Za-z0-9]*" <>
            "|[0-9a-fA-F]{16,}" <>
            "|[A-Za-z0-9]+:[0-9a-fA-F]{32,})"

  # A `{name}` that `of/1` put in place of an id.
  @name ~r/\A\{[^\/{}]*\}\z/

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

  @doc """
  rule_path/1 is the path a rule made from `pattern` names: the pattern up to its first
  `{name}`, then `*`, which a rule reads as every path that starts so
  (`/v1/runs/{run}/artifacts` is `/v1/runs/*`); a pattern with no `{name}` is its path
  whole. Nil where the policy's grammar cannot say it (`Apiary.Policy.Grammar.path?/1`),
  and for a pattern that already holds a `*`, which a rule would read as more than the
  path.
  """
  @spec rule_path(String.t()) :: String.t() | nil
  def rule_path(pattern) when is_binary(pattern) do
    segments = String.split(pattern, "/")

    path =
      case Enum.find_index(segments, &Regex.match?(@name, &1)) do
        nil -> pattern
        at -> (segments |> Enum.take(at) |> Enum.join("/")) <> "/*"
      end

    if not String.contains?(pattern, "*") and Grammar.path?(path), do: path
  end

  @doc """
  sql_regex/1 is a PostgreSQL regular expression that a path matches when its pattern is
  `pattern`: each `{name}` an id in any of the forms, the rest the same text.
  """
  @spec sql_regex(String.t()) :: String.t()
  def sql_regex(pattern) when is_binary(pattern) do
    body =
      pattern
      |> String.split("/")
      |> Enum.map_join("/", fn segment ->
        if Regex.match?(@name, segment), do: @sql_id, else: escape(segment)
      end)

    "^" <> body <> "$"
  end

  defp escape(text), do: Regex.replace(~r/[\\^$.|?*+()\[\]{}]/, text, "\\\\\\0")

  @doc "id?/1 is whether a path segment is an id."
  @spec id?(String.t()) :: boolean
  def id?(""), do: false

  def id?(segment),
    do: Enum.any?([@digits, @uuid, @prefixed, @hex, @digest], &Regex.match?(&1, segment))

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

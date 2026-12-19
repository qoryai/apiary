defmodule Apiary.Runs.PathPattern do
  @moduledoc """
  The pattern of a path a run reached, as the Network access pages list a host's paths:
  each id in it replaced by `{name}`, the name the segment before it in the singular, so
  the requests to one resource with different ids read as one pattern.
  `/v1/runs/4f4d5746-95d1-4104-82a9-f4faa2c3a542/artifacts` is `/v1/runs/{run}/artifacts`.

  A segment is an id in the forms recorded paths have: a UUID (a run of the run API), a
  prefixed id, letters, `_`, then letters and digits with a digit among them (an artifact
  version, `av_t4ps1xf3r0s65ebs`), a hex string of 16 or more characters (a registry's
  names, `a2821c4abc332987`) or a digest (`sha256:` and its hex). An id with no word before
  it, first or right after another id, is `{id}`. Worked out when a page is read; nothing
  of it is stored.
  """

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  @hex ~r/\A[0-9a-f]{16,}\z/i
  @digest ~r/\A[a-z0-9]+:[0-9a-f]{32,}\z/i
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

  def id?(segment),
    do: Enum.any?([@uuid, @prefixed, @hex, @digest], &Regex.match?(&1, segment))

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

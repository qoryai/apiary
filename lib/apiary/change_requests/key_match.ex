defmodule Apiary.ChangeRequests.KeyMatch do
  # The key step of the integration contract's rules that link a change request to a work
  # item (its README, How the control plane links a change request to a work item, step 3):
  # which tickets' keys the texts of one change request name (`matches/2`). It reads no
  # database.
  #
  # Case is ignored by Unicode simple case folding (`fold/1`), the C and S entries of
  # Unicode's `CaseFolding.txt`, with no Turkic mapping and no normalisation. Each code
  # point folds to one code point, so a place in a folded text is the same place in the
  # text. The code point before a key and the one after it are read in the text as it was
  # sent, and neither may be a letter (category L) or a digit (Nd).
  @moduledoc false

  @typedoc """
  A work item as the key step reads it: the key of its ticket, whether the ticket's source
  declares `keys_unique`, and whether the work item is open.
  """
  @type candidate :: %{
          required(:key) => String.t() | nil,
          required(:keys_unique) => boolean,
          required(:open) => boolean,
          optional(any) => any
        }

  @doc """
  matches/2 is the candidates whose key is in one of `texts`, the title and the texts of a
  change request, each searched apart. Only open candidates count, whichever source each
  is from. A key that two of them have, once folded, matches neither. The one candidate of
  a key matches only where its source declares `keys_unique`.
  """
  @spec matches([String.t()], [candidate]) :: [candidate] when candidate: candidate()
  def matches(texts, candidates) do
    texts = Enum.map(texts, &{utf32(&1), fold(&1)})

    candidates
    |> Enum.filter(&(&1.open and is_binary(&1.key)))
    |> Enum.group_by(&fold(&1.key))
    |> Enum.flat_map(fn
      {key, [%{keys_unique: true} = only]} ->
        if Enum.any?(texts, &in?(&1, key)), do: [only], else: []

      {_key, _ambiguous_or_not_unique} ->
        []
    end)
  end

  @doc """
  fold/1 is `text` after Unicode simple case folding, in UTF-32, four bytes for each code
  point.
  """
  @spec fold(String.t()) :: binary
  def fold(text),
    do: for(<<code::utf8 <- text>>, into: <<>>, do: <<simple(code)::utf32>>)

  # `:string.casefold/1` is full folding, the C and F entries. One code point is a C entry,
  # or a code point that folds to itself. Several are an F entry, which gives way to the
  # code point's S entry, or to the code point where it has none.
  defp simple(code) do
    case :string.casefold([code]) do
      [folded] -> folded
      _full -> special(code)
    end
  end

  # The S entries of `CaseFolding.txt`, Unicode 17.0.
  defp special(0x1E9E), do: 0xDF
  defp special(code) when code in 0x1F88..0x1F8F, do: code - 8
  defp special(code) when code in 0x1F98..0x1F9F, do: code - 8
  defp special(code) when code in 0x1FA8..0x1FAF, do: code - 8
  defp special(code) when code in [0x1FBC, 0x1FCC, 0x1FFC], do: code - 9
  defp special(0x1FD3), do: 0x0390
  defp special(0x1FE3), do: 0x03B0
  defp special(0xFB05), do: 0xFB06
  defp special(code), do: code

  defp utf32(text), do: for(<<code::utf8 <- text>>, into: <<>>, do: <<code::utf32>>)

  defp in?({text, folded}, key), do: found?(text, folded, key, 0)

  # Whether `key` is in `folded` at the byte `from` or after it, as a whole word. The next
  # search starts one byte on, so occurrences that overlap are each looked at, and one that
  # does not start at a code point is no occurrence.
  defp found?(text, folded, key, from) do
    case :binary.match(folded, key, scope: {from, byte_size(folded) - from}) do
      :nomatch ->
        false

      {at, size} ->
        (rem(at, 4) == 0 and not word?(text, at - 4) and not word?(text, at + size)) or
          found?(text, folded, key, at + 1)
    end
  end

  # Whether the code point at the byte `at` is a letter or a digit; false past either end.
  defp word?(text, at) when at < 0 or at >= byte_size(text), do: false

  defp word?(text, at) do
    <<code::utf32>> = binary_part(text, at, 4)
    <<code::utf8>> =~ ~r/\A[\p{L}\p{Nd}]\z/u
  end
end

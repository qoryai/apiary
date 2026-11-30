defmodule Apiary.Contract.MustUnderstand do
  @moduledoc false

  # The `must_understand` of a contract document: the members the reader must understand,
  # each a JSON Pointer (RFC 6901) counted from the document. The contracts' readers
  # ignore a member that their schema does not define, at any depth, and refuse a
  # document whose `must_understand` lists a pointer to a member that the reader does not
  # read.
  #
  # `check/2` takes the value of the document's `must_understand`, `:absent` when the
  # document has none, and the reader's pointers, the members it reads. Each pointer is
  # written as a list of member names, with `:index` for any index of a list:
  # `["offers", :index, "arch"]` is `/offers/0/arch`, `/offers/1/arch` and so on. A
  # pointer may end with `{:below, read?}`: a pointer below the members before it is the
  # reader's when `read?`, given the rest of the pointer, such as `/name`, returns true.
  # `:ok` for an absent list, and for a list of which each entry is one of the reader's
  # pointers; `:error` otherwise.
  #
  # The bounds of every schema's `must_understand` are checked before any entry is
  # compared: a list of at most 32 entries, none twice, each a string of at most 256
  # characters (its bytes bounded at 1,024 first, then its code points counted), with no
  # line feed, and with `~` only as `~0` or `~1`. `must_understand` itself
  # is no member, so a pointer to it is refused. Names match by exact case. A member name
  # of the contracts has no `~` and no `/`, so no escaped pointer is one of the reader's.

  @max_pointers 32
  @max_bytes 1024
  @max_length 256

  @type pointer :: [String.t() | :index | {:below, (String.t() -> boolean)}]

  @spec check(term, [pointer]) :: :ok | :error
  def check(:absent, _reads), do: :ok

  def check(list, reads) when is_list(list) do
    if bounded?(list) and Enum.all?(list, &read?(&1, reads)), do: :ok, else: :error
  end

  def check(_value, _reads), do: :error

  # `pointer` written as a JSON Pointer, with `index` for each list index, `"0"` unless
  # given, and `/**` for a `{:below, read?}`. For the tests that hold a reader's pointers
  # to its schema's pattern.
  @spec write(pointer, String.t()) :: String.t()
  def write(pointer, index \\ "0") do
    Enum.map_join(pointer, fn
      :index -> "/" <> index
      {:below, _read?} -> "/**"
      name -> "/" <> name
    end)
  end

  defp bounded?(list) do
    length(Enum.take(list, @max_pointers + 1)) <= @max_pointers and
      Enum.all?(list, &entry?/1) and length(Enum.uniq(list)) == length(list)
  end

  defp entry?(entry) when is_binary(entry) and byte_size(entry) <= @max_bytes do
    String.valid?(entry) and length(String.codepoints(entry)) <= @max_length and
      not String.contains?(entry, "\n") and not Regex.match?(~r/~(?![01])/, entry)
  end

  defp entry?(_entry), do: false

  defp read?("/" <> rest, reads) do
    segments = String.split(rest, "/")
    Enum.any?(reads, &matches?(&1, segments))
  end

  defp read?(_entry, _reads), do: false

  defp matches?([], []), do: true

  defp matches?([{:below, read?}], [_ | _] = segments),
    do: read?.("/" <> Enum.join(segments, "/"))

  defp matches?([:index | pointer], [segment | rest]),
    do: index?(segment) and matches?(pointer, rest)

  defp matches?([name | pointer], [name | rest]), do: matches?(pointer, rest)
  defp matches?(_pointer, _segments), do: false

  defp index?("0"), do: true
  defp index?(<<first, _::binary>> = segment) when first in ?1..?9, do: digits?(segment)
  defp index?(_segment), do: false

  defp digits?(segment), do: segment |> String.to_charlist() |> Enum.all?(&(&1 in ?0..?9))
end

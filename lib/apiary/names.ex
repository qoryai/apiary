defmodule Apiary.Names do
  @moduledoc """
  The characters that a text a person types may contain, where other people read it.
  Such texts are names and labels, such as a workspace's name or an access key's label.
  They are also texts of several lines, such as a comment or a first instruction.

  No such text may contain a control character (C0, DEL, C1). It may not contain a format
  character either (category Cf). Cf covers the bidirectional controls, the zero-width
  space, the byte order mark, the soft hyphen and the tag characters. The line and
  paragraph separators (U+2028, U+2029) are refused too. Each of these can hide part of
  the text, or make the text read otherwise than it is.

  The join controls ZWNJ and ZWJ stay allowed: a name in some scripts needs them, and so
  does an emoji sequence. With `lines: true`, tab and line feed are allowed too. With
  `lines: :crlf`, carriage return is allowed as well, for a text kept as it was written.

  An organisation's name refuses the same control and format characters. It has more
  rules too (`Apiary.Organisations.Organisation.validate_name/2`).
  """
  use Gettext, backend: ApiaryWeb.Gettext
  import Ecto.Changeset

  @refused ~r/(?![\x{200C}\x{200D}])[\p{Cc}\p{Cf}\x{2028}\x{2029}]/u
  # The same, but for tab and line feed: a text of several lines.
  @refused_in_lines ~r/(?![\x{9}\x{A}\x{200C}\x{200D}])[\p{Cc}\p{Cf}\x{2028}\x{2029}]/u
  # The same, but for carriage return too: a text of several lines kept as written.
  @refused_in_crlf_lines ~r/(?![\x{9}\x{A}\x{D}\x{200C}\x{200D}])[\p{Cc}\p{Cf}\x{2028}\x{2029}]/u

  @doc """
  validate_characters/3 refuses a `field` of `changeset` that is not UTF-8 text (`must be
  UTF-8 text`) or that contains a control character, a format character but ZWNJ and ZWJ, or
  a line or paragraph separator (`must not contain control characters`).

  With `lines: true`, for a text of several lines a person writes, tab and line feed are
  allowed too; every other character above stays refused, the carriage return among
  them, which the caller turns into a line feed first where it takes one. With
  `lines: :crlf`, the carriage return is allowed too, for a text kept as it was written.
  """
  @spec validate_characters(Ecto.Changeset.t(), atom, keyword) :: Ecto.Changeset.t()
  def validate_characters(changeset, field, opts \\ []) do
    validate_change(changeset, field, fn ^field, value ->
      cond do
        not String.valid?(value) ->
          [{field, dgettext_noop("errors", "must be UTF-8 text")}]

        Regex.match?(pattern(opts), value) ->
          [{field, dgettext_noop("errors", "must not contain control characters")}]

        true ->
          []
      end
    end)
  end

  @doc """
  refused?/2 is true when `text` is not UTF-8 text or contains a character that
  `validate_characters/3` refuses, with the same `lines:` option.
  """
  @spec refused?(String.t(), keyword) :: boolean
  def refused?(text, opts \\ []) when is_binary(text),
    do: not String.valid?(text) or Regex.match?(pattern(opts), text)

  @doc """
  drop_refused/1 is `text` without the bytes that are not UTF-8 text and without the
  characters that `validate_characters/3` refuses in a text of one line.
  """
  @spec drop_refused(String.t()) :: String.t()
  def drop_refused(text) when is_binary(text),
    do: text |> String.replace_invalid("") |> String.replace(@refused, "")

  @doc """
  blank?/1 is true when `text` is empty or has only white space, U+200C and U+200D. The
  join controls have no glyph, so a text of only them is blank.
  """
  @spec blank?(String.t()) :: boolean
  def blank?(text) when is_binary(text),
    do: text |> String.replace(["\u200C", "\u200D"], "") |> String.trim() == ""

  defp pattern(opts), do: lines_pattern(Keyword.get(opts, :lines, false))

  defp lines_pattern(false), do: @refused
  defp lines_pattern(true), do: @refused_in_lines
  defp lines_pattern(:crlf), do: @refused_in_crlf_lines
end

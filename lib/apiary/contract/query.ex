defmodule Apiary.Contract.Query do
  @moduledoc """
  The reading of a query string that the run list, the variable list and the run
  diagnostics share (`Apiary.Runs.RunList`, `Apiary.VariablesApi`,
  `Apiary.Runs.Diagnostics`): a pair's name and value as Plug decodes them, the rule of a
  slug, the rule of a number, and a parameter's name as a refusal shows it.
  """

  @max_parameter 64
  @number ~r/\A[1-9][0-9]{0,18}\z/
  @max_number 9_223_372_036_854_775_807

  @doc """
  slug/0 is the rule of an organisation's or a workspace's slug, as the source of a regular
  expression without anchors: 1 to 40 lower-case letters, digits and hyphens, with no
  hyphen at either end.
  """
  @spec slug() :: String.t()
  def slug, do: "[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?"

  @doc """
  number/1 is the whole number that `value` shows in decimal digits with no leading zero,
  from 1 to #{@max_number}, or `:error`.
  """
  @spec number(String.t()) :: {:ok, pos_integer} | :error
  def number(value) do
    with true <- Regex.match?(@number, value),
         number when number <= @max_number <- String.to_integer(value) do
      {:ok, number}
    else
      _outside -> :error
    end
  end

  @doc """
  pair/1 is the name and the value of `pair`, a part of the query between two `&`, each
  percent-decoded as Plug decodes a query, each `+` a space. A pair without `=` has an
  empty value. A malformed escape is kept as written.
  """
  @spec pair(String.t()) :: {String.t(), String.t()}
  def pair(pair) do
    case String.split(pair, "=", parts: 2) do
      [name, value] -> {decode(name), decode(value)}
      [name] -> {decode(name), ""}
    end
  end

  defp decode(text) do
    URI.decode_www_form(text)
  rescue
    ArgumentError -> text
  end

  @doc """
  shown/1 is `name` as a refusal shows it: valid UTF-8, each control character replaced
  with U+FFFD, its first #{@max_parameter} characters.
  """
  @spec shown(String.t()) :: String.t()
  def shown(name) do
    name
    |> String.replace_invalid("\u{FFFD}")
    |> String.replace(~r/[\x00-\x1f\x7f]/u, "\u{FFFD}")
    |> String.codepoints()
    |> Enum.take(@max_parameter)
    |> Enum.join()
  end
end

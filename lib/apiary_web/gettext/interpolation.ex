defmodule ApiaryWeb.Gettext.Interpolation do
  @moduledoc """
  The interpolation of both Gettext backends: `Gettext.Interpolation.Default`, except in a
  message called with the binding `format_count: true`, where `%{count}` shows the count
  with the language's separators (`ApiaryWeb.Format.number/1`): "at most 4,096
  characters". Gettext sets `count` to the bare number in every plural message, so a
  caller cannot give it formatted; the plural is still chosen by the bare number.
  """
  @behaviour Gettext.Interpolation

  alias Gettext.Interpolation.Default

  @impl true
  def runtime_interpolate(message, bindings),
    do: Default.runtime_interpolate(message, format_count(bindings))

  @impl true
  defmacro compile_interpolate(message_type, message, bindings) do
    quote do
      require Gettext.Interpolation.Default

      Gettext.Interpolation.Default.compile_interpolate(
        unquote(message_type),
        unquote(message),
        ApiaryWeb.Gettext.Interpolation.format_count(unquote(bindings))
      )
    end
  end

  @impl true
  defdelegate message_format, to: Default

  @doc false
  # The bindings with `count` formatted where `format_count` asks for it, else as given.
  def format_count(%{format_count: true, count: count} = bindings) when is_integer(count),
    do: %{bindings | count: ApiaryWeb.Format.number(count)}

  def format_count(bindings), do: bindings
end

defmodule Apiary.Integrations.Links do
  @moduledoc """
  Makes the link of a reference: the page of an external system where a person opens it.
  The link comes from the templates that an adapter's description lists (`links`,
  `Apiary.Integrations.Description`), by the steps of the section Links in the README of the
  integration contract (`contracts/integration/v1/README.md` in the integrations
  repository).
  """

  @typedoc "A place on a system, as an address has it; nil members for no address."
  @type place :: %{
          :system => String.t() | nil,
          :path => String.t() | nil,
          optional(atom) => term
        }

  @doc """
  The link of `reference` from `links`, the entries of a description, each a `system` and a
  `template`. `target` is the adapter's stored target for the collection of the reference,
  nil for none. nil, for plain text, where the reference or the target has no address, the
  two are on different systems, no entry is for that system, or a value of the template
  has an empty segment, `.` or `..`. nil too where the reference has the address of the
  target: it is the collection itself, and a template is for what is in a collection.
  """
  @spec fill([%{String.t() => String.t()}], place, place | nil) :: String.t() | nil
  def fill(_links, %{system: system, path: path}, %{system: system, path: path}), do: nil

  def fill(links, %{system: system, path: path}, %{system: system, path: collection_path})
      when is_binary(system) and is_binary(path) and is_binary(collection_path) do
    values = %{"{collection_path}" => collection_path, "{path}" => path}

    with %{"template" => template} <- Enum.find(links, &(&1["system"] == system)),
         used = Enum.filter(Map.keys(values), &String.contains?(template, &1)),
         true <- Enum.all?(used, &path?(values[&1])),
         link = String.replace(template, used, &written(values[&1])),
         {:ok, %URI{scheme: "https", host: ^system, userinfo: nil}} <- URI.new(link) do
      link
    else
      _none -> nil
    end
  end

  def fill(_links, _reference, _target), do: nil

  defp path?(value), do: value |> String.split("/") |> Enum.all?(&(&1 not in ["", ".", ".."]))

  # A value as the path of a link has it: every byte outside the unreserved characters of a
  # URI and `/` is `%XX`.
  defp written(value), do: URI.encode(value, &(&1 == ?/ or URI.char_unreserved?(&1)))
end

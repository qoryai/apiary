defmodule Apiary.Adapters.RunCredential do
  # A credential an adapter gave for one run (`Apiary.Adapters.Calls.run_credential/3`):
  # `document`, the Forager contract's credential document with only the members Qory
  # Apiary reads (`version`, `token`, `expires_at` and `apply`, and of each apply item
  # `hosts`, `scheme`, `username`, `header` and `paths`), and `expires_at`, nil where it
  # does not expire. Any other member of the adapter's answer is left out, so no member
  # that Qory Apiary did not check reaches a run.
  # Nothing here writes it to the database or a log. `inspect` shows `expires_at` alone,
  # so no log line, error or crash report contains the token.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  @derive {Inspect, only: [:expires_at]}
  @enforce_keys [:document]
  defstruct [:document, :expires_at]

  @type t :: %__MODULE__{document: map, expires_at: DateTime.t() | nil}

  @document_keys ~w(apply expires_at token version)
  @apply_keys ~w(header hosts paths scheme username)

  @doc false
  # new/1 wraps a credential document that `Apiary.Adapters.CallWire.answer/4` read.
  @spec new(map) :: t
  def new(%{} = document) do
    expires_at =
      case document do
        %{"expires_at" => value} ->
          {:ok, time, _offset} = DateTime.from_iso8601(String.upcase(value))
          time

        %{} ->
          nil
      end

    %__MODULE__{document: read(document), expires_at: expires_at}
  end

  # The document with only the members Qory Apiary reads, at each level. Today the reader
  # of the answer (`credential?/2` in `Apiary.Adapters.CallWire`) refuses any other member,
  # so this takes nothing away. A reader that opens it must check `must_understand` before
  # this strip, as a listed member taken away here would never be refused.
  defp read(document) do
    case Map.take(document, @document_keys) do
      %{"apply" => items} = read when is_list(items) ->
        %{read | "apply" => Enum.map(items, &apply_item/1)}

      read ->
        read
    end
  end

  defp apply_item(%{} = item), do: Map.take(item, @apply_keys)
  defp apply_item(item), do: item
end

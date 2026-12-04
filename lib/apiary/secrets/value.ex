defmodule Apiary.Secrets.Value do
  @moduledoc """
  One value of a stored secret: its value id, a lowercase slug unique in the secret, or
  none for a secret's one value, and the value itself, only ever stored encrypted
  (`Apiary.Secrets.Cipher`): `nonce` and `ciphertext`, under the data key of its secret's
  level: its workspace's (`data_key_id`), or, for a secret of an organisation, which has
  no workspace, its organisation's (`organisation_data_key_id`).

  The value is write-only. The virtual `value` carries a plaintext only into a changeset,
  and `Apiary.Secrets` takes it out before the row is written: no struct it returns holds
  one. The plaintext, the nonce and the ciphertext are redacted from `inspect/2` and are
  not encoded to JSON.
  """
  use Ecto.Schema
  use Gettext, backend: ApiaryWeb.Gettext
  import Ecto.Changeset

  @typedoc "A value of a stored secret."
  @type t :: %__MODULE__{}

  @value_id ~r/\A[a-z0-9][a-z0-9_.-]{0,63}\z/
  @value_max 16_384

  @derive {Jason.Encoder, only: [:value_id, :inserted_at, :updated_at]}
  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "secret_values" do
    field :value_id, :string
    field :value, :string, virtual: true, redact: true
    field :nonce, :binary, redact: true
    field :ciphertext, :binary, redact: true
    # When the value was last set, by this server's clock: at its insert and at each new
    # value, never at a rename (`Apiary.ModelKeys.record/4`).
    field :value_set_at, :utc_datetime_usec
    # The last 4 characters of a model provider's key that is not a sign-in, written with
    # the value (`hint/1`); nil for every other value. It is derived from the secret, so it
    # is redacted from `inspect/2` and not encoded to JSON.
    field :hint, :string, redact: true
    # The name a person gives a model provider's key (`label_changeset/2`), nil for none
    # and for every other value.
    field :label, :string

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :secret, Apiary.Secrets.Secret
    belongs_to :data_key, Apiary.Secrets.DataKey
    belongs_to :organisation_data_key, Apiary.Secrets.OrganisationDataKey
    belongs_to :created_by, Apiary.Accounts.User
    belongs_to :updated_by, Apiary.Accounts.User

    timestamps(type: :utc_datetime_usec)
  end

  @label_max 60

  @hint_min 12
  @hint_length 4
  # A hint is at most this many code points: four characters that each carry many
  # combining marks would not fit the column.
  @hint_max 16

  @doc """
  The number `n` of a value id `key-<n>`, 1 to 9 digits only, with no sign (so it fits
  `secrets.last_key_number`); nil for a value id of another form.
  """
  @spec key_number(String.t() | nil) :: non_neg_integer | nil
  def key_number("key-" <> digits) when byte_size(digits) in 1..9 do
    if digits =~ ~r/\A[0-9]+\z/, do: String.to_integer(digits)
  end

  def key_number(_value_id), do: nil

  @doc """
  The value id of a model provider's key that follows the highest `key-<n>` among
  `value_ids` (`key-1` for none). A value id of another form does not count. It is for a
  secret that is being created, which has no deleted key; `Apiary.Secrets.next_key_id/1`
  is for a secret that has one.
  """
  @spec next_key_id([String.t() | nil]) :: String.t()
  def next_key_id(value_ids), do: "key-#{highest_key_number(value_ids) + 1}"

  @doc "The highest number among the `key-<n>` value ids of `value_ids`, 0 for none."
  @spec highest_key_number([String.t() | nil]) :: non_neg_integer
  def highest_key_number(value_ids),
    do: value_ids |> Enum.map(&key_number/1) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> 0 end)

  @doc "The fewest characters a value has when it keeps a hint."
  @spec hint_min() :: pos_integer
  def hint_min, do: @hint_min

  @doc """
  The hint of a key's value: its last 4 characters, for a value of at least 12 characters
  once the whitespace at its ends is trimmed, counted as characters and not bytes (`é` is
  one); nil for a shorter value, for text that is not UTF-8, for a value whose last 4
  characters have more than 16 code points and for a value whose last 4 characters have
  a control character, a format character (Unicode category `Cf`, such as U+202E, which
  reorders the text next to it) or a line or paragraph separator (U+2028, U+2029): the
  identity line shows the hint. The hint is a part of the secret: only a model
  provider's key that is not a sign-in has one (`Apiary.Secrets`).
  """
  @spec hint(term) :: String.t() | nil
  def hint(value) when is_binary(value) do
    with true <- String.valid?(value),
         trimmed = String.trim(value),
         true <- String.length(trimmed) >= @hint_min,
         hint = trimmed |> String.graphemes() |> Enum.take(-@hint_length) |> Enum.join(),
         true <- length(String.codepoints(hint)) <= @hint_max,
         false <- String.match?(hint, ~r/[[:cntrl:]\p{Cf}\p{Zl}\p{Zp}]/u) do
      hint
    else
      _none -> nil
    end
  end

  def hint(_value), do: nil

  @doc "The most bytes a value has."
  @spec value_max() :: pos_integer
  def value_max, do: @value_max

  @doc "The most characters a model provider key's name has."
  @spec label_max() :: pos_integer
  def label_max, do: @label_max

  @doc """
  The changeset of the name of a model provider's key, `label` in `attrs`: without the
  whitespace at its ends, nil for a blank name (`Apiary.Names.blank?/1`), at most
  #{@label_max} characters, counted as code points, and with no control or format
  character (`Apiary.Names.validate_characters/3`). Names need not be unique. Without
  `label` in `attrs`, the name stays.
  """
  @spec label_changeset(t, map) :: Ecto.Changeset.t()
  def label_changeset(value, attrs) do
    value
    |> cast(attrs, [:label], empty_values: [nil])
    |> update_change(:label, &blank_label/1)
    |> validate_length(:label, max: @label_max, count: :codepoints)
    |> Apiary.Names.validate_characters(:label)
  end

  # Text that is not UTF-8 is left for `Apiary.Names.validate_characters/3` to refuse.
  defp blank_label(label) when is_binary(label) do
    cond do
      not String.valid?(label) -> label
      Apiary.Names.blank?(label) -> nil
      true -> String.trim(label)
    end
  end

  defp blank_label(label), do: label

  @doc "The rule a value id keeps: `^[a-z0-9][a-z0-9_.-]{0,63}$`."
  @spec value_id_format() :: Regex.t()
  def value_id_format, do: @value_id

  @doc """
  The fields a listing loads: every field but the nonce and the ciphertext, which stay in
  the database for everything but sealing.
  """
  @spec public_fields() :: [atom]
  def public_fields, do: __schema__(:fields) -- [:nonce, :ciphertext]

  @doc """
  The changeset of a value: `value`, the plaintext, required, UTF-8 text of 1 to
  #{@value_max} bytes with no NUL; and `value_id`, required when `opts[:value_id]` is
  `:required`, optional otherwise.
  """
  @spec changeset(t, map, keyword) :: Ecto.Changeset.t()
  def changeset(value, attrs, opts \\ []) do
    value
    |> cast(attrs, [:value, :value_id], empty_values: [nil])
    |> validate_value()
    |> value_id_changeset(opts[:value_id] || :optional)
  end

  @doc "The changeset of a value's value id alone, as a rename takes it."
  @spec value_id_changeset(t | Ecto.Changeset.t(), :required | :optional) ::
          Ecto.Changeset.t()
  def value_id_changeset(value_or_changeset, rule)

  def value_id_changeset(%__MODULE__{} = value, rule),
    do: value |> change() |> value_id_changeset(rule)

  def value_id_changeset(%Ecto.Changeset{} = changeset, rule) do
    changeset
    |> update_change(:value_id, &normalise_value_id/1)
    |> value_id_rule(rule)
    |> validate_format(:value_id, @value_id,
      message:
        dgettext_noop(
          "errors",
          "must be lowercase letters, digits, ., _ and -, starting with a letter or digit, at most 64"
        )
    )
    |> unique_constraint(:value_id,
      name: :secret_values_value_id_index,
      message: dgettext_noop("errors", "is already a value ID of this secret")
    )
  end

  defp value_id_rule(changeset, :required), do: validate_required(changeset, [:value_id])

  defp value_id_rule(changeset, :optional), do: changeset

  # The checks never put the value in a message.
  defp validate_value(changeset) do
    changeset = validate_required(changeset, [:value])

    case get_change(changeset, :value) do
      value when is_binary(value) ->
        cond do
          value == "" ->
            add_error(changeset, :value, dgettext_noop("errors", "can't be blank"),
              validation: :required
            )

          byte_size(value) > @value_max ->
            add_error(
              changeset,
              :value,
              dgettext_noop("errors", "must be at most %{count} bytes"),
              count: @value_max
            )

          not String.valid?(value) ->
            add_error(changeset, :value, dgettext_noop("errors", "must be UTF-8 text"))

          String.contains?(value, <<0>>) ->
            add_error(changeset, :value, dgettext_noop("errors", "must not contain a NUL byte"))

          true ->
            changeset
        end

      _ ->
        changeset
    end
  end

  @doc """
  normalise_value_id/1 is a value id as the changeset stores it: trimmed, and nil for a
  blank one.
  """
  @spec normalise_value_id(term) :: term
  def normalise_value_id(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  def normalise_value_id(value), do: value
end

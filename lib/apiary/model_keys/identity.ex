defmodule Apiary.ModelKeys.Identity do
  @moduledoc """
  The identity line of a model provider's key, and the name a page shows for the key: the
  key's label, the name a person gave it (`Apiary.Secrets.Value.label_changeset/2`), else
  its identity line (`display_name/2`). Every page, entry of the Activity page and sentence
  of a run's page shows a key by that name; where a key has a label, a page shows the
  identity line under it. The value id (`key-1`, `key-2`, …) that Qory Apiary sets when
  the key is added is internal, and no page shows it.

  The line is the provider's name (`provider.name`, as Edit key shows it), a
  middle dot and the text that distinguishes the keys of the provider:

    * a sign-in, `OpenAI subscription · dana@example.com`: the `email` claim of the
      sign-in's `id_token`; else, for a sign-in with no email, `OpenAI subscription · account
      …4f2a`, the last 4 characters of its account id (`Apiary.ModelKeys.Login`);
    * any other key, `Anthropic API · …9c2e`: the hint, the last 4 characters of the value
      (`Apiary.Secrets.Value.hint/1`);
    * the provider's name alone for a key with none of these: a key whose value has fewer
      than 12 characters, and a key saved before the hint existed.

  Two keys may have the same line, and the same label. The line and the label are text, to
  be shown as they are: the names and the email come from people and from the provider's
  token. An entry of the Activity page stores the line and the label when the entry is
  written (`details_for_value_id/2`, `details_for_key/2`) and keeps them.
  """

  import Ecto.Query, warn: false

  alias Apiary.Connections.Connection
  alias Apiary.ModelKeys.Login
  alias Apiary.Repo
  alias Apiary.Secrets.Value

  @separator " · "
  @tail 4

  @doc """
  The identity line of a key of the provider named `name`, from the key's hint, `hint`,
  and its sign-in's row, `login`, nil for a key with none (`Apiary.ModelKeys.Login.by_key/1`).
  """
  @spec line(String.t(), String.t() | nil, Login.t() | nil) :: String.t()
  def line(name, hint, login)

  def line(name, _hint, %Login{email: email}) when is_binary(email),
    do: name <> @separator <> email

  def line(name, _hint, %Login{account_id: account_id}) when is_binary(account_id),
    do: name <> @separator <> "account …" <> tail(account_id)

  def line(name, hint, nil) when is_binary(hint) and hint != "",
    do: name <> @separator <> "…" <> hint

  def line(name, _hint, _login), do: name

  @doc """
  The identity line of `value`, a key of `provider` that has its `hint` loaded, as
  `line/3` makes it; `logins` is the provider's sign-ins by the key's row id
  (`Apiary.ModelKeys.Login.by_key/1`).
  """
  @spec of(Connection.t(), Value.t(), %{Ecto.UUID.t() => Login.t()}) :: String.t()
  def of(%Connection{name: name}, %Value{} = value, logins),
    do: line(name, value.hint, Map.get(logins, value.id))

  @doc """
  The identity lines of `values`, keys of `provider` that have their `hint` loaded, by the
  key's row id: one read of the provider's sign-ins for all of them.
  """
  @spec lines(Connection.t(), [Value.t()]) :: %{Ecto.UUID.t() => String.t()}
  def lines(%Connection{} = provider, values) do
    logins = Login.by_key(provider)
    Map.new(values, &{&1.id, of(provider, &1, logins)})
  end

  @doc """
  The name a page shows for a key: its label, `label` or the label of an
  `Apiary.Secrets.Value`, else its identity line, `line`. The one rule for every place
  that names a key.
  """
  @spec display_name(Value.t() | String.t() | nil, String.t() | nil) :: String.t() | nil
  def display_name(%Value{label: label}, line), do: display_name(label, line)
  def display_name(label, _line) when is_binary(label) and label != "", do: label
  def display_name(_label, line), do: line

  @doc """
  The name a page shows for the key of `provider` with the row id `row_id`
  (`display_name/2`), read from the database, `provider.name` alone for a key that is not
  there.
  """
  @spec name_for_key(Connection.t(), Ecto.UUID.t()) :: String.t()
  def name_for_key(%Connection{} = provider, row_id), do: name_of(provider, by_row(row_id))

  @doc """
  The name a page shows for the key of `provider` with the value id `value_id`
  (`display_name/2`), read from the database, `provider.name` alone for a key that is not
  there.
  """
  @spec name_for_value_id(Connection.t(), String.t()) :: String.t()
  def name_for_value_id(%Connection{} = provider, value_id),
    do: name_of(provider, by_value_id(value_id))

  @doc """
  What an entry of the Activity page stores about the key of `provider` with the row id
  `row_id`, read from the database: `identity`, its identity line, `provider.name` alone
  for a key that is not there, and `label`, its label, only for a key that has one.
  """
  @spec details_for_key(Connection.t(), Ecto.UUID.t()) :: %{atom => String.t()}
  def details_for_key(%Connection{} = provider, row_id),
    do: details_of(provider, by_row(row_id))

  @doc """
  What an entry of the Activity page stores about the key of `provider` with the value id
  `value_id`, as `details_for_key/2` has it. A write reads it before it deletes the key, or
  after it sets the key's value or label, and stores it in its entry.
  """
  @spec details_for_value_id(Connection.t(), String.t()) :: %{atom => String.t()}
  def details_for_value_id(%Connection{} = provider, value_id),
    do: details_of(provider, by_value_id(value_id))

  @doc """
  The row id and the name a page shows (`display_name/2`) of the key of `provider` with
  the value id `value_id`, `{row_id, name}`, nil for a key that is not there: a page links
  a key's page by its row id.
  """
  @spec ref(Connection.t(), String.t()) :: {Ecto.UUID.t(), String.t()} | nil
  def ref(%Connection{} = provider, value_id) do
    case fetch(provider, by_value_id(value_id)) do
      {row_id, line, label} -> {row_id, display_name(label, line)}
      nil -> nil
    end
  end

  defp by_row(row_id), do: dynamic([v], v.id == ^row_id)
  defp by_value_id(value_id), do: dynamic([v], v.value_id == ^value_id)

  defp name_of(provider, match) do
    case fetch(provider, match) do
      {_row_id, line, label} -> display_name(label, line)
      nil -> provider.name
    end
  end

  defp details_of(provider, match) do
    case fetch(provider, match) do
      {_row_id, line, label} when is_binary(label) -> %{identity: line, label: label}
      {_row_id, line, nil} -> %{identity: line}
      nil -> %{identity: provider.name}
    end
  end

  defp fetch(
         %Connection{secret_id: secret_id, organisation_id: organisation_id} = provider,
         match
       )
       when is_binary(secret_id) do
    key =
      Repo.one(
        from v in Value,
          left_join: l in Login,
          on: l.secret_value_id == v.id,
          where: v.secret_id == ^secret_id and v.organisation_id == ^organisation_id,
          where: ^match,
          select: {v.id, v.hint, v.label, l}
      )

    case key do
      {row_id, hint, label, login} -> {row_id, line(provider.name, hint, login), label}
      nil -> nil
    end
  end

  defp fetch(%Connection{}, _match), do: nil

  # The last 4 characters of an account id, all of a shorter one.
  defp tail(account_id), do: String.slice(account_id, -@tail, @tail)
end

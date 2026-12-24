defmodule Apiary.ModelChoices.ModelList do
  # The model list of each model provider of the catalogue, by the name of its description
  # (`provider`): its `models` and the newest model of each family (`families`), as
  # `Apiary.ModelChoices.Listed` has them, and the day models.dev listed them
  # (`listed_on`). The instance has one list, in the database, so every node and every
  # restart reads the same.
  #
  # The release has a copy, `priv/models/suggestions.json`, which
  # `mix apiary.models.update` wrote; it is read when this module is compiled. A provider
  # with no row has the copy's list. `Apiary.Release.migrate/1` merges a copy newer than
  # the row into it (`merge_release/0`), and the daily job stores what models.dev lists
  # (`store/2`). Both keep the models a list no longer has, not offered, so a choice of one
  # keeps working.
  #
  # shortcut: a provider's models are one JSON value, read whole, and the models no longer
  # offered are never deleted. OpenRouter's, the longest, has about 400 models and loses
  # about 1,500 a year; give each model a row if a read of it takes over 10 ms.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Apiary.ModelChoices.Listed
  alias Apiary.Repo

  @typedoc "The model list of one provider."
  @type t :: %__MODULE__{}

  @primary_key {:provider, :string, autogenerate: false}
  schema "model_lists" do
    field :listed_on, :date
    field :models, :map, default: %{}
    field :families, :map, default: %{}

    timestamps(type: :utc_datetime_usec)
  end

  @release_path Path.expand("../../../priv/models/suggestions.json", __DIR__)
  @external_resource @release_path
  @release @release_path |> File.read!() |> Jason.decode!()
  @released_on Date.from_iso8601!(@release["date"])
  @released (for {provider, listed} <- @release["providers"], into: %{} do
               models = Map.new(listed, &Map.pop!(&1, "id"))
               {provider, %{models: models, families: Listed.families(models, %{})}}
             end)

  @doc false
  # read/1 is the lists of `providers`, names of the catalogue, by name: the stored one,
  # else the release's copy, else an empty list. One query.
  @spec read([String.t()]) :: %{optional(String.t()) => t}
  def read(providers) do
    providers = providers |> Enum.reject(&is_nil/1) |> Enum.uniq()
    stored = if providers == [], do: %{}, else: stored(providers)
    Map.new(providers, &{&1, stored[&1] || released(&1)})
  end

  defp stored(providers) do
    from(l in __MODULE__, where: l.provider in ^providers)
    |> Repo.all()
    |> Map.new(&{&1.provider, &1})
  end

  defp released(provider) do
    copy = Map.get(@released, provider, %{models: %{}, families: %{}})
    struct!(%__MODULE__{provider: provider, listed_on: @released_on}, copy)
  end

  @doc false
  # store/2 stores the lists `lists` (`Apiary.ModelChoices.ModelsDev`), as models.dev has
  # them on the day `listed_on`, each merged into the provider's list.
  @spec store([{String.t(), Listed.models()}], Date.t()) :: :ok
  def store(lists, %Date{} = listed_on) do
    in_turn(fn ->
      were = read(Enum.map(lists, &elem(&1, 0)))

      for {provider, newer} <- lists,
          was = were[provider],
          do: put(was, Listed.had(newer, was.models), listed_on)
    end)
  end

  @doc false
  # merge_release/0 merges the release's copy into each stored list that is older than it.
  # A stored list of the copy's day or later stays: models.dev was read after the copy.
  @spec merge_release() :: :ok
  def merge_release do
    in_turn(fn ->
      for {provider, was} <- stored(Map.keys(@released)),
          Date.before?(was.listed_on, @released_on),
          do: put(was, @released[provider].models, @released_on)
    end)
  end

  defp put(%__MODULE__{} = was, newer, listed_on) do
    models = Listed.merge(was.models, newer)

    was
    |> Ecto.Changeset.change(
      models: models,
      families: Listed.families(models, was.families),
      listed_on: listed_on
    )
    |> Repo.insert_or_update!()
  end

  # Two writers of the lists take turns, each reading what the other wrote.
  defp in_turn(fun) do
    {:ok, _lists} =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended('apiary:model-lists', 0))")
        fun.()
      end)

    :ok
  end
end

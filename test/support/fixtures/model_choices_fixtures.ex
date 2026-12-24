defmodule Apiary.ModelChoicesFixtures do
  # Tier maps for saves of model choices: a save at levels 4, 5 and 6 needs every tier of
  # `Apiary.ModelChoices.Resolution.tiers/0`, read here so no test names the tiers.
  @moduledoc false

  alias Apiary.{Connections, ModelChoices, Repo}
  alias Apiary.Connections.Connection
  alias Apiary.ModelChoices.{ModelList, Resolution}

  @doc """
  every_tier/2 is a tier map with every tier on `model`, a model id, or on the default
  model of the provider `model` (`Connections.default_model/1`), `any-model` for a
  provider whose description lists none; with `effort` on each tier where it is not nil.
  """
  def every_tier(model, effort \\ nil)

  def every_tier(%Connection{} = provider, effort),
    do: every_tier(Connections.default_model(provider) || "any-model", effort)

  def every_tier(model, effort) when is_binary(model) do
    entry = if effort, do: %{"model" => model, "effort" => effort}, else: %{"model" => model}
    Map.new(Resolution.tiers(), &{&1, entry})
  end

  @doc """
  every_family/2 is a tier map with every tier on the newest model of `family`, with
  `effort` on each tier where it is not nil.
  """
  def every_family(family, effort \\ nil) do
    entry = if effort, do: %{"family" => family, "effort" => effort}, else: %{"family" => family}
    Map.new(Resolution.tiers(), &{&1, entry})
  end

  @doc """
  exact_models/2 is the models that `Apiary.ModelChoices.suggestions/2` offers by their id,
  without each family's newest model.
  """
  def exact_models(provider, runtime \\ ModelChoices.default_runtime()) do
    provider
    |> ModelChoices.suggestions(runtime)
    |> Enum.filter(&(&1.offered and not String.starts_with?(&1.id, "~")))
  end

  @doc """
  store_models!/3 stores a later list of the provider kind `kind`, as the daily job does,
  with these models alone, each `{id, title, release_date, effort}` of `family`.
  """
  def store_models!(kind, family, models) do
    models =
      Map.new(models, fn {id, title, date, effort} ->
        {id, %{"title" => title, "family" => family, "release_date" => date, "effort" => effort}}
      end)

    :ok = ModelList.store([{kind, models}], Date.utc_today())
  end

  @doc """
  tiered/2 is `attrs`, a save of `Apiary.ModelChoices.put_choice/4` at `place`, with every
  tier on one model where the place is at level 4, 5 or 6 and `attrs` sends a provider and
  no tiers: the model `attrs` sends where a tier takes it (`Resolution.tier_ok?/2`), else
  the provider's default model (`every_tier/2`). Any other `attrs` is as given.
  """
  def tiered(attrs, place) do
    attrs = Map.new(attrs)
    string_keys? = Map.has_key?(attrs, "provider")
    provider_id = attrs[:provider] || attrs["provider"]
    sends_tiers? = Map.has_key?(attrs, :tiers) or Map.has_key?(attrs, "tiers")

    cond do
      not needs_every_tier?(place) or sends_tiers? or is_nil(provider_id) ->
        attrs

      provider = Repo.get_by(Connection, public_id: provider_id) ->
        model = attrs[:model] || attrs["model"]

        tiers =
          if is_binary(model) and
               Resolution.tier_ok?(Apiary.ModelChoices.resolution_provider(provider), model),
             do: every_tier(model),
             else: every_tier(provider)

        Map.put(attrs, if(string_keys?, do: "tiers", else: :tiers), tiers)

      true ->
        attrs
    end
  end

  @doc """
  fallback_attrs/3 is a fallback of `provider` as a save of
  `Apiary.ModelChoices.put_choice/4` sends it: on the runtime named `runtime`, the
  catalogue's default (`Apiary.ModelChoices.default_runtime/0`) where it is nil, with
  `tiers`, or every tier on the provider's default model (`every_tier/2`) where it is nil.
  """
  def fallback_attrs(%Connection{} = provider, tiers \\ nil, runtime \\ nil),
    do: %{
      provider: provider.public_id,
      runtime: runtime || Apiary.ModelChoices.default_runtime().name,
      tiers: tiers || every_tier(provider)
    }

  @doc """
  put_choice/4 is `Apiary.ModelChoices.put_choice/4` with `attrs` as `tiered/2` gives them.
  """
  def put_choice(scope, place, attrs, chain \\ "organisation"),
    do: Apiary.ModelChoices.put_choice(scope, place, tiered(attrs, place), chain)

  defp needs_every_tier?(place),
    do: place in [:organisation, :workspace] or match?({:workspace, _workflow}, place)
end

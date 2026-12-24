defmodule Apiary.ModelChoicesSuggestionsTest do
  # `Apiary.ModelChoices.suggestions/2` against the committed
  # `priv/models/suggestions.json`, the list of an instance that has stored none, and
  # against a stored list. The expectations are read from the file and the descriptions, so
  # a release that writes the file again changes no test.
  use Apiary.DataCase, async: true

  import Apiary.ModelChoicesFixtures, only: [store_models!: 3]

  alias Apiary.{Connections, ModelChoices}
  alias Apiary.Connections.Connection
  alias Apiary.Kinds.Providers

  @file_models ("priv/models/suggestions.json" |> File.read!() |> Jason.decode!())["providers"]

  defp connection(kind) do
    {:ok, description} = Providers.fetch(kind)
    %Connection{provider_kind: kind, description_sha256: description.sha256}
  end

  defp suggestions(kind, runtime \\ ModelChoices.default_runtime()),
    do: ModelChoices.suggestions(connection(kind), runtime)

  defp exact(suggestions), do: Enum.reject(suggestions, &String.starts_with?(&1.id, "~"))

  test "the file has every provider of the catalogue, its models in the order of the id" do
    assert Enum.sort(Map.keys(@file_models)) == Enum.map(Providers.list(), & &1.name)

    for {_kind, models} <- @file_models do
      ids = Enum.map(models, & &1["id"])
      assert ids == Enum.sort(ids)
      assert ids == Enum.uniq(ids)
    end
  end

  test "each provider gets the list's models, the default model first of them" do
    for %{name: kind} <- Providers.list() do
      ids = kind |> suggestions() |> exact() |> Enum.map(& &1.id)
      default = Connections.default_model(connection(kind))

      assert Enum.sort(ids) ==
               Enum.sort(
                 Enum.uniq(Enum.map(@file_models[kind], & &1["id"]) ++ List.wrap(default))
               )

      assert List.first(ids) == default
    end
  end

  test "each family has its newest model first, as (latest), then its versions by id" do
    assert [
             %{id: "~claude-opus", title: "Claude Opus (latest)", offered: true, effort: effort},
             %{id: "claude-opus-5-5"} | _rest
           ] = suggestions = suggestions("anthropic")

    assert "high" in effort

    families = Map.new(@file_models["anthropic"], &{&1["id"], &1["family"]})

    # Each family is one block: its newest model, then its models.
    assert [{"~claude-opus", _opus} | _others] =
             blocks =
             suggestions
             |> Enum.chunk_while(
               nil,
               fn
                 %{id: "~" <> _family = id}, nil -> {:cont, {id, []}}
                 %{id: "~" <> _family = id}, block -> {:cont, block, {id, []}}
                 %{id: id}, {latest, ids} -> {:cont, {latest, ids ++ [id]}}
               end,
               &{:cont, &1, nil}
             )

    for {"~" <> family, ids} <- blocks, id <- ids, families[id] do
      assert families[id] == family
    end

    assert {"~claude-sonnet", sonnets} = List.keyfind(blocks, "~claude-sonnet", 0)
    dated = Enum.filter(sonnets, &families[&1])
    assert dated == Enum.sort(dated)
  end

  test "a family's name is its id's words as the newest title spells them" do
    titles = Map.new(suggestions("openai"), &{&1.id, &1.title})
    assert titles["~gpt-sol"] == "GPT Sol (latest)"
  end

  test "a title comes from the list, effort values from the description, else from the list" do
    runtime = %{ModelChoices.default_runtime() | effort_values: ["low", "high"]}

    for kind <- ~w(anthropic openrouter) do
      described = Map.new(Connections.provider_models(connection(kind)), &{&1["id"], &1})
      listed = Map.new(@file_models[kind], &{&1["id"], &1})

      for model <- exact(suggestions(kind, runtime)) do
        assert model.title == (listed[model.id] || described[model.id])["title"]
        effort = (described[model.id] || listed[model.id])["effort"] || []
        assert model.effort == Enum.filter(["low", "high"], &(&1 in effort))
      end
    end
  end

  test "OpenRouter's Claude Opus 5.6, which its description lacks, has models.dev's effort values" do
    id = "anthropic/claude-opus-5.6"
    refute Enum.any?(Connections.provider_models(connection("openrouter")), &(&1["id"] == id))

    assert %{effort: ~w(low medium high xhigh max)} =
             Enum.find(suggestions("openrouter"), &(&1.id == id))
  end

  test "the Claude providers offer Claude Fable 5.1 and 5.2, with their effort values" do
    for {kind, fable, old} <- [
          {"anthropic", "claude-fable-5-2", "claude-fable-5-1"},
          {"claude-subscription", "claude-fable-5-2", "claude-fable-5-1"},
          {"openrouter", "anthropic/claude-fable-5.2", "anthropic/claude-fable-5.1"}
        ] do
      suggested = Map.new(suggestions(kind), &{&1.id, &1})
      assert %{title: "Claude Fable 5.2", effort: [_ | _], offered: true} = suggested[fable]
      assert %{title: "Claude Fable 5.1", effort: [_ | _], offered: true} = suggested[old]
    end
  end

  test "a model that left the list is there, not offered; the default model always is" do
    store_models!("anthropic", "claude-opus", [{"claude-opus-9", "Claude Opus 9", "2027-01", []}])
    suggested = Map.new(suggestions("anthropic"), &{&1.id, &1})

    assert %{offered: true} = suggested["claude-opus-9"]
    assert %{offered: false, title: "Claude Opus 5"} = suggested["claude-opus-5"]
    assert %{offered: true} = suggested["claude-opus-5-5"]
    assert %{offered: true} = suggested["~claude-opus"]
    assert %{offered: false} = suggested["~claude-sonnet"]
  end

  test "a family with a tie has no (latest)" do
    tied = for id <- ~w(a-1 b-1), do: {id, id, "2027-01-01", []}
    store_models!("deepseek", "tied", tied)
    ids = Enum.map(suggestions("deepseek"), & &1.id)
    assert "a-1" in ids and "b-1" in ids
    refute "~tied" in ids
  end

  test "a provider whose description and list have no model gets none" do
    assert suggestions("litellm") == []
  end
end

defmodule Apiary.ModelChoices.ListedTest do
  # The newest model of each family, by data: ids, families and release dates.
  use ExUnit.Case, async: true

  alias Apiary.ModelChoices.Listed

  # The models `dates`, `{id, release date}`, of the family `family`.
  defp models(dates, family \\ "fam") do
    Map.new(dates, fn {id, date} ->
      {id, %{"title" => id, "family" => family, "release_date" => date}}
    end)
  end

  defp newest(models, was \\ %{}), do: Listed.families(models, was)["fam"]

  test "the newest is the latest by date, and a version is no variant of a shorter id" do
    models = models([{"opus-5", "2026-07-24"}, {"opus-5-6", "2026-12-21"}])
    assert newest(models) == "opus-5-6"
    assert Listed.families(%{"alone" => %{"title" => "Alone"}}, %{}) == %{}
  end

  test "a variant, a dated snapshot and an alias are never the newest" do
    for id <- ~w(sol-6.2-healthcare sol-6.2:free sol-6.2-20261001 sol-6.2-2026-10-01 sol-latest) do
      assert newest(models([{"sol-6.2", "2026-10-20"}, {id, "2026-12-01"}])) == "sol-6.2", id
    end

    # A snapshot of a model the family lacks stands for itself.
    assert newest(models([{"sol-6.2-20261001", "2026-10-01"}])) == "sol-6.2-20261001"
  end

  test "a suffix of v and a number is a version; a date or other letters after it are not" do
    ultra = {"sakana/fugu-ultra", "2026-06-15"}

    for id <- ~w(sakana/fugu-ultra-v2 sakana/fugu-ultra-v2.1) do
      assert newest(models([ultra, {id, "2026-09-11"}])) == id

      for suffix <- ~w(-20261001 -2026-10-01 -healthcare :free -v3-fast) do
        later = {id <> suffix, "2026-12-01"}
        assert newest(models([ultra, {id, "2026-09-11"}, later])) == id, suffix
      end
    end

    for suffix <- ~w(-20261001 -vision -v2x) do
      assert newest(models([ultra, {"sakana/fugu-ultra" <> suffix, "2026-12-01"}])) ==
               "sakana/fugu-ultra",
             suffix
    end
  end

  test "a tie has no newest, and a later one keeps the newest the family had" do
    tie = models([{"a-1", "2026-10-20"}, {"b-1", "2026-10-20"}, {"a-0", "2026-01-01"}])
    assert newest(tie) == nil
    assert newest(tie, %{"fam" => "a-0"}) == "a-0"
  end

  test "a model no longer offered is not the newest, and a family with none keeps its last" do
    models = models([{"a-1", "2026-01-01"}, {"a-2", "2026-02-01"}])
    left = put_in(models, ["a-2", "offered"], false)
    assert newest(left) == "a-1"

    gone = Map.new(models, fn {id, model} -> {id, Map.put(model, "offered", false)} end)
    assert newest(gone, %{"fam" => "a-2"}) == "a-2"
  end

  test "a list after another keeps the models that left, not offered" do
    old = models([{"a-1", "2026-01-01"}, {"a-2", "2026-02-01"}])
    new = models([{"a-2", "2026-02-01"}, {"a-3", "2026-03-01"}])
    merged = Listed.merge(old, new)

    assert Map.keys(merged) == ["a-1", "a-2", "a-3"]
    assert for({id, model} <- merged, Listed.offered?(model), do: id) == ["a-2", "a-3"]

    # A model that comes back is offered again.
    assert merged |> Listed.merge(old) |> Map.fetch!("a-1") |> Listed.offered?()
  end

  test "a family's name has each word as the newest model's title spells it" do
    assert Listed.name("gpt-sol", "GPT-6.2 Sol") == "GPT Sol"
    assert Listed.name("claude-opus", "Claude Opus 5.6") == "Claude Opus"
    assert Listed.name("deepseek-flash", "DeepSeek V4.1 Flash 1214") == "DeepSeek Flash"
    assert Listed.name("some-family", "Other 2") == "Some Family"
  end

  test "the release's list has one newest model for each family of a first-party provider" do
    providers = "priv/models/suggestions.json" |> File.read!() |> Jason.decode!()

    for name <- ~w(anthropic openai deepseek) do
      models = Map.new(providers["providers"][name], &Map.pop!(&1, "id"))
      families = Listed.families(models, %{})

      for {_id, %{"family" => family} = model} <- models, Listed.offered?(model) do
        assert is_map_key(families, family), "#{name} #{family}"
      end

      # Never a variant, whatever its date.
      for {family, id} <- families,
          {other, %{"family" => ^family}} <- models,
          other != id,
          do: refute(String.starts_with?(id, other) and id =~ ~r/-[a-z]+\z/ and other =~ ~r/\d/)
    end
  end
end

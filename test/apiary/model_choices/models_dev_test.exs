defmodule Apiary.ModelChoices.ModelsDevTest do
  # What the daily job and the Mix task take of a models.dev list, and what they refuse. No
  # test downloads anything: a request goes to the `Req.Test` stub.
  use ExUnit.Case, async: true

  alias Apiary.ModelChoices.ModelsDev

  @api "test/fixtures/models_dev/api.json" |> File.read!() |> Jason.decode!()

  defp models(name) do
    {:ok, {[{^name, models}], _left_out}} = ModelsDev.build(@api, [name])
    models
  end

  defp download(plug) do
    Req.Test.stub(ModelsDev, plug)
    ModelsDev.download(["anthropic"])
  end

  test "a model has its title, family, release date and effort values" do
    assert models("anthropic")["claude-opus-5-6"] == %{
             "title" => "Claude Opus 5.6",
             "family" => "claude-opus",
             "release_date" => "2026-12-21",
             "effort" => ~w(low medium high xhigh max)
           }

    # Values of another form are left out, and the model stays.
    assert models("anthropic")["claude-fable-5-2"]["effort"] == ["low", "high"]
    assert models("openrouter")["example/tee"] == %{"title" => "Example"}
  end

  test "an undated alias has no (latest) in its title, and a dated snapshot has its date" do
    assert %{
             "claude-haiku-4-5" => %{"title" => "Claude Haiku 4.5"},
             "claude-haiku-4-5-20251001" => %{"title" => "Claude Haiku 4.5 (2025-10-01)"}
           } = models("anthropic")
  end

  test "a model that calls no tools, or is deprecated, is not offered" do
    openai = models("openai")
    assert %{"offered" => false} = openai["text-embedding-3-large"]
    assert %{"offered" => false} = openai["gpt-5-mini"]
    refute is_map_key(openai["gpt-6-astra"], "offered")
  end

  test "one model per id: the first in the order of the title" do
    {:ok, {[{"deepseek", models}], left_out}} = ModelsDev.build(@api, ["deepseek"])
    assert models["deepseek-v4-pro"]["title"] == "DeepSeek V4 Pro"
    assert {"deepseek", "deepseek-v4-pro", "another model has the same id"} in left_out
  end

  test "a subscription has the models of its provider's API, and litellm none" do
    names = ~w(openai-subscription openai litellm claude-subscription anthropic)
    {:ok, {lists, _left_out}} = ModelsDev.build(@api, names)

    assert [
             {"anthropic", claude},
             {"claude-subscription", claude},
             {"litellm", none},
             {"openai", gpt},
             {"openai-subscription", gpt}
           ] = lists

    assert none == %{}
    assert map_size(claude) == 9
  end

  test "refuses a provider it does not map, or that is missing, empty, broken or too long" do
    list = fn models -> ModelsDev.build(%{"deepseek" => %{"models" => models}}, ["deepseek"]) end
    good = %{"id" => "good", "name" => "Good"}

    assert {:error, "Add example to @sources in " <> _path} = ModelsDev.build(@api, ["example"])

    assert ModelsDev.build(Map.delete(@api, "deepseek"), ["deepseek"]) ==
             {:error, "The models.dev list has no models object for deepseek."}

    none = {:error, "models.dev lists no usable model for deepseek."}
    assert list.(%{}) == none
    assert list.(%{"good" => Map.put(good, "status", "deprecated")}) == none

    assert {:ok, _lists} = list.(%{"good" => good, "a" => 1})

    assert list.(%{"good" => good, "a" => 1, "b" => 2}) ==
             {:error,
              "models.dev lists 2 wrong entries for deepseek, more than its 1 usable models."}

    many = Map.new(1..1_001, &{"m-#{&1}", %{"id" => "m-#{&1}", "name" => "M #{&1}"}})
    assert list.(many) == {:error, "models.dev lists 1001 models for deepseek, over 1000."}
  end

  test "a download is read as a saved copy is, and a failed one is an error" do
    assert {:ok, {[{"anthropic", models}], []}} = download(&Req.Test.json(&1, @api))
    assert models == models("anthropic")

    assert download(&Plug.Conn.send_resp(&1, 503, "")) ==
             {:error, "The download of https://models.dev/api.json returned HTTP 503."}

    assert {:error, "The models.dev list is not JSON: " <> _reason} =
             download(&Plug.Conn.send_resp(&1, 200, "<html>"))

    assert {:error, "The download of https://models.dev/api.json failed: " <> _reason} =
             download(&Req.Test.transport_error(&1, :econnrefused))
  end
end

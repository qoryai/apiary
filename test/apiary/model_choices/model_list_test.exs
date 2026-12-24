defmodule Apiary.ModelChoices.ModelListTest do
  # The instance's model lists: the release's copy first, then what the daily job stores.
  # No test downloads anything: a request goes to the `Req.Test` stub.
  use Apiary.DataCase, async: true
  use Oban.Testing, repo: Apiary.Repo

  import ExUnit.CaptureLog

  alias Apiary.ModelChoices.{Listed, ModelList, ModelListJob, ModelsDev}

  @api "test/fixtures/models_dev/api.json" |> File.read!() |> Jason.decode!()
  @released "priv/models/suggestions.json" |> File.read!() |> Jason.decode!()

  defp anthropic, do: ModelList.read(["anthropic"])["anthropic"]
  defp released(name), do: Map.new(@released["providers"][name], &Map.pop!(&1, "id"))

  defp perform(plug) do
    Req.Test.stub(ModelsDev, plug)
    perform_job(ModelListJob, %{})
  end

  describe "read/1" do
    test "is the release's copy while nothing is stored, and an empty list for another name" do
      assert %{"anthropic" => list, "example" => other} =
               ModelList.read(["anthropic", "example", nil, "anthropic"])

      assert list.models == released("anthropic")
      assert list.listed_on == Date.from_iso8601!(@released["date"])
      assert other.models == %{} and other.families == %{}
      assert Repo.aggregate(ModelList, :count) == 0
    end

    test "has the newest model of each family of the release's copy" do
      families = anthropic().families

      for family <- ~w(claude-opus claude-sonnet claude-haiku claude-fable) do
        assert %{"family" => ^family} = released("anthropic")[families[family]]
      end
    end
  end

  describe "the daily job" do
    @describetag needs: [:factory, :secrets]

    test "stores one list for the instance, and keeps the models that left, not offered" do
      before = anthropic().models
      assert perform(&Req.Test.json(&1, @api)) == :ok

      list = anthropic()
      assert list.listed_on == Date.utc_today()
      assert list.families["claude-opus"] == "claude-opus-5-6"
      assert Listed.offered?(list.models["claude-opus-5-6"])

      # The saved copy has no Claude Sonnet 5; the release's list has.
      assert %{"claude-sonnet-5" => %{"title" => "Claude Sonnet 5"}} = before
      assert %{"offered" => false, "title" => "Claude Sonnet 5"} = list.models["claude-sonnet-5"]
      assert Enum.sort(Map.keys(before) -- Map.keys(list.models)) == []

      # A model the list never offered is not kept.
      openai = ModelList.read(["openai"])["openai"]
      refute is_map_key(openai.models, "text-embedding-3-large")
    end

    test "changes nothing when the download fails or is refused" do
      assert perform(&Req.Test.json(&1, @api)) == :ok
      stored = Repo.all(ModelList)

      for plug <- [
            &Plug.Conn.send_resp(&1, 503, ""),
            &Req.Test.transport_error(&1, :timeout),
            &Req.Test.json(&1, %{}),
            &Req.Test.json(&1, put_in(@api, ["openrouter", "models"], %{}))
          ] do
        log =
          capture_log(fn -> assert perform(plug) == {:error, :model_list_not_read} end)

        assert log =~ "the model list stays as it is: "
        assert Repo.all(ModelList) == stored
      end
    end

    test "a family keeps its newest model when a later list has a tie" do
      assert perform(&Req.Test.json(&1, @api)) == :ok

      tie = %{
        "id" => "claude-opus-other",
        "name" => "Claude Opus Other",
        "family" => "claude-opus",
        "release_date" => "2026-12-21"
      }

      api = put_in(@api, ["anthropic", "models", "claude-opus-other"], tie)
      assert perform(&Req.Test.json(&1, api)) == :ok
      assert anthropic().families["claude-opus"] == "claude-opus-5-6"
      assert is_map_key(anthropic().models, "claude-opus-other")
    end
  end

  describe "merge_release/0" do
    # The stored list of Anthropic, of the day `listed_on`: one model the release's copy
    # does not have, the newest of its family.
    defp stored!(listed_on) do
      Repo.insert!(%ModelList{
        provider: "anthropic",
        listed_on: listed_on,
        models: %{
          "claude-opus-9" => %{
            "title" => "Claude Opus 9",
            "family" => "claude-opus",
            "release_date" => "2027-01-01"
          }
        },
        families: %{"claude-opus" => "claude-opus-9"}
      })
    end

    test "merges a newer copy into the stored list, and keeps the models that left" do
      day = Date.from_iso8601!(@released["date"])
      stored!(Date.add(day, -1))
      assert ModelList.merge_release() == :ok

      list = anthropic()
      assert list.listed_on == day
      assert list.models["claude-opus-9"]["offered"] == false
      assert Map.delete(list.models, "claude-opus-9") == released("anthropic")
      assert %{"family" => "claude-opus"} = released("anthropic")[list.families["claude-opus"]]
    end

    test "leaves a stored list of the copy's day or later, and stores nothing for the others" do
      for days <- [0, 5] do
        Repo.delete_all(ModelList)
        stored!(Date.add(Date.from_iso8601!(@released["date"]), days))
        assert ModelList.merge_release() == :ok
        assert Map.keys(anthropic().models) == ["claude-opus-9"]
        assert Repo.aggregate(ModelList, :count) == 1
      end
    end
  end
end

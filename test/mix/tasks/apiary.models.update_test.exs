defmodule Mix.Tasks.Apiary.Models.UpdateTest do
  # `mix apiary.models.update` against a saved copy of the models.dev list, trimmed to a
  # few models of each mapped provider, with entries it must leave out beside them; no
  # test downloads anything.
  use ExUnit.Case, async: false

  alias Mix.Tasks.Apiary.Models.Update

  @moduletag :tmp_dir

  @fixture "test/fixtures/models_dev/api.json"

  @args ["--file", @fixture, "--date", "2026-12-24"]

  @expected "test/fixtures/models_dev/suggestions.json"

  setup %{tmp_dir: dir} do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
    %{output: Path.join(dir, "suggestions.json")}
  end

  test "writes each provider's models in the order of the id, the same bytes each run", %{
    output: output
  } do
    Update.run(@args ++ ["--output", output])
    assert File.read!(output) == File.read!(@expected)

    assert_received {:mix_shell, :info, [line]}

    assert line ==
             "Wrote #{output}: anthropic 9, claude-subscription 9, deepseek 2, litellm 0, openai 3, openai-subscription 3, openrouter 6."

    Update.run(@args ++ ["--output", output])
    assert File.read!(output) == File.read!(@expected)
    assert Path.wildcard(output <> ".*") == []
  end

  test "leaves out and prints each deprecated model and each odd id, title or entry", %{
    output: output
  } do
    Update.run(@args ++ ["--output", output])

    left_out =
      for {:mix_shell, :error, [line]} <- Process.info(self(), :messages) |> elem(1), do: line

    assert left_out == [
             ~s|Left out deepseek "deepseek-v4-flash": models.dev marks it deprecated.|,
             ~s|Left out deepseek "deepseek-v4-pro": another model has the same id.|,
             ~s|Left out openai "gpt-5-mini": models.dev marks it deprecated.|,
             ~s|Left out openai "text-embedding-3-large": it calls no tools.|,
             ~s|Left out openai-subscription "gpt-5-mini": models.dev marks it deprecated.|,
             ~s|Left out openai-subscription "text-embedding-3-large": it calls no tools.|,
             ~s|Left out openrouter "example bad id": the id is not 1 to 128 letters, digits and ._:/@+-, from a letter or digit.|,
             ~s|Left out openrouter "example/markup": the title is not 1 to 128 letters, digits, spaces and .,:()/+&'_-, from a letter or digit.|,
             ~s|Left out openrouter "example/no-title": it has no title string.|,
             ~s|Left out openrouter "google/gemini-2.5-pro": models.dev marks it deprecated.|,
             ~s|Left out openrouter "openai/o3-mini": another model has the same id.|,
             ~s|Left out openrouter "~anthropic/claude-opus-latest": the id is not 1 to 128 letters, digits and ._:/@+-, from a letter or digit.|,
             "Left out openrouter nil: it is not an object with an id."
           ]
  end

  test "a model that leaves models.dev stays in the file, not offered, with what it had", %{
    tmp_dir: dir,
    output: output
  } do
    Update.run(@args ++ ["--output", output])

    api = @fixture |> File.read!() |> Jason.decode!()
    {_opus, api} = pop_in(api, ["anthropic", "models", "claude-opus-4-7"])
    api = put_in(api, ["anthropic", "models", "claude-opus-5-5", "status"], "deprecated")
    later = Path.join(dir, "later.json")
    File.write!(later, Jason.encode!(api))

    Update.run(["--file", later, "--date", "2026-12-25", "--output", output])

    assert %{"date" => "2026-12-25", "providers" => %{"anthropic" => models}} =
             output |> File.read!() |> Jason.decode!()

    assert [
             %{"id" => "claude-opus-4-7", "title" => "Claude Opus 4.7"},
             %{"id" => "claude-opus-5-5", "effort" => [_ | _]}
           ] = Enum.filter(models, &(&1["offered"] == false))
  end

  test "refuses a file over 32 MB and input that is not a JSON object, and writes nothing", %{
    tmp_dir: dir,
    output: output
  } do
    File.write!(output, "kept")

    big = Path.join(dir, "big.json")
    {:ok, file} = :file.open(big, [:write, :raw, :binary])
    :ok = :file.pwrite(file, 32_000_000, "x")
    :ok = :file.close(file)

    assert_raise Mix.Error, "#{big} has 32000001 bytes, over the limit of 32000000.", fn ->
      Update.run(["--file", big, "--output", output])
    end

    for {body, message} <- [
          {"{\"anthropic\": ", ~r/\AThe models.dev list is not JSON: /},
          {"[1, 2]", ~r/\AThe models.dev list is not a JSON object\.\z/},
          {~s({"anthropic": {"models": []}}), ~r/no models object for anthropic/}
        ] do
      bad = Path.join(dir, "bad.json")
      File.write!(bad, body)
      assert_raise Mix.Error, message, fn -> Update.run(["--file", bad, "--output", output]) end
    end

    assert File.read!(output) == "kept"
  end
end

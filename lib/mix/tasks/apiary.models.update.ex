defmodule Mix.Tasks.Apiary.Models.Update do
  @shortdoc "Writes the release's model lists from the model list of models.dev"

  @moduledoc false

  # Writes `priv/models/suggestions.json`: for each model provider of the catalogue, one
  # file of `priv/contract/integration/descriptions/`, the models that the Model field
  # offers (`Apiary.ModelChoices.suggestions/3`), from the model list of models.dev. A
  # release runs it and commits the file (`docs/releases.md`). An instance starts with it,
  # and an upgrade merges it into the list the instance has
  # (`Apiary.ModelChoices.ModelList`), which a daily job reads from models.dev.
  #
  #     mix apiary.models.update                    # download https://models.dev/api.json
  #     mix apiary.models.update --file api.json    # read a saved copy of it instead
  #     mix apiary.models.update --date 2026-12-24  # the day of that copy, else today
  #     mix apiary.models.update --output out.json  # write there, not to the priv file
  #
  # What it takes and what it refuses is `Apiary.ModelChoices.ModelsDev`'s: a refusal stops
  # the task, and nothing is written. Each model not offered is printed with the reason. A
  # model that the file has and models.dev no longer offers stays in the file with
  # `offered` false, so a choice of it keeps working (`Apiary.ModelChoices.Listed`).
  #
  # The file is one JSON object: `date`, the day of the list, and `providers`, in the order
  # of their name, each a list of models in the order of the id, one model a line, so the
  # same input gives the same bytes. It is written to a temporary file beside the output,
  # then renamed onto it.

  use Mix.Task

  alias Apiary.ModelChoices.{Listed, ModelsDev}

  @output "priv/models/suggestions.json"
  @descriptions "priv/contract/integration/descriptions"

  @impl Mix.Task
  def run(args) do
    {opts, _rest} =
      OptionParser.parse!(args, strict: [file: :string, date: :string, output: :string])

    output = Keyword.get(opts, :output, @output)
    date = if opts[:date], do: Date.from_iso8601!(opts[:date]), else: Date.utc_today()

    names =
      @descriptions
      |> Path.join("*.json")
      |> Path.wildcard()
      |> Enum.map(&Path.basename(&1, ".json"))

    if names == [],
      do:
        Mix.raise(
          "Run the task from the repository root: #{@descriptions} has no .json file here."
        )

    read = if path = opts[:file], do: ModelsDev.file(path, names), else: ModelsDev.download(names)

    case read do
      {:ok, {lists, left_out}} -> write(output, date, lists, left_out)
      {:error, message} -> Mix.raise(message)
    end
  end

  defp write(output, date, lists, left_out) do
    for {provider, id, reason} <- left_out,
        do:
          Mix.shell().error(
            "Left out #{provider} #{inspect(id, printable_limit: 80, limit: 5)}: #{reason}."
          )

    were = file(output)

    lists =
      for {provider, newer} <- lists do
        was = Map.get(were, provider, %{})
        {provider, Listed.merge(was, Listed.had(newer, was))}
      end

    write!(output, encode(lists, date))

    counts =
      Enum.map_join(lists, ", ", fn {provider, models} ->
        "#{provider} #{Enum.count(models, fn {_id, model} -> Listed.offered?(model) end)}"
      end)

    Mix.shell().info("Wrote #{output}: #{counts}.")
  end

  # The models of the file at `path` by provider, each by id; none for no file.
  defp file(path) do
    case File.read(path) do
      {:ok, body} ->
        for {provider, models} <- Jason.decode!(body)["providers"],
            into: %{},
            do: {provider, Map.new(models, &Map.pop!(&1, "id"))}

      {:error, :enoent} ->
        %{}
    end
  end

  defp encode(lists, date) do
    providers =
      Enum.map_join(lists, ",\n", fn {provider, models} ->
        "    " <> Jason.encode!(provider) <> ": " <> list(Enum.sort(models))
      end)

    ~s({\n  "date": "#{date}",\n  "providers": {\n#{providers}\n  }\n}\n)
  end

  defp list([]), do: "[]"

  defp list(models) do
    "[\n" <> Enum.map_join(models, ",\n", &("      " <> line(&1))) <> "\n    ]"
  end

  defp line({id, model}) do
    members =
      for key <- ~w(title family release_date effort offered),
          is_map_key(model, key),
          do: {key, model[key]}

    Jason.encode!(Jason.OrderedObject.new([{"id", id} | members]))
  end

  defp write!(output, bytes) do
    File.mkdir_p!(Path.dirname(output))
    temp = "#{output}.#{System.unique_integer([:positive])}.tmp"

    try do
      File.write!(temp, bytes)
      File.rename!(temp, output)
    after
      File.rm(temp)
    end
  end
end

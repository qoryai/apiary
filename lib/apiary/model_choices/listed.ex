defmodule Apiary.ModelChoices.Listed do
  # The models of one provider's model list, by id, and the newest model of each family:
  # what `Apiary.ModelChoices.ModelList` stores and `mix apiary.models.update` writes.
  # Pure, and by data alone: a new provider, family or model needs no change here.
  #
  # A model is a map of its `title`, and, where models.dev has them, its `family`, its
  # `release_date` and its `effort` values; `offered` is there, false, only for a model
  # that the list no longer offers.
  #
  # **The newest of a family** is its offered model with the latest release date, leaving
  # out, by its id:
  #
  #   * a variant: the id of another model of the family, then a suffix with a letter,
  #     such as `gpt-6.2-sol-healthcare` or `glm-5.3-flash:tee`. A suffix without one,
  #     or of `v` and a number, is a version: `claude-opus-5-6` is no variant of
  #     `claude-opus-5`, nor `fugu-ultra-v2` of `fugu-ultra`;
  #   * a snapshot: the id of another model of the family, then a date, such as
  #     `claude-haiku-4-5-20251001`;
  #   * an alias: an id that ends in `latest`.
  #
  # Two models with the latest date are a tie. A family with a tie, or with no such model
  # any more, keeps the newest model it had, and has none if it had none.
  @moduledoc false

  @family ~r/\A[a-z0-9][a-z0-9._-]{0,63}\z/
  @version ~r/\A-v\d+(\.\d+)*\z/
  @snapshot ~r/[-@:](\d{4})-?(\d{2})-?(\d{2})\z/

  @typedoc "One model of a list: its `title`, and `family`, `release_date`, `effort` and `offered`."
  @type model :: %{required(String.t()) => String.t() | [String.t()] | false}

  @typedoc "The models of a list, by id."
  @type models :: %{optional(String.t()) => model}

  @typedoc "The id of the newest model of each family that has one, by the family's id."
  @type families :: %{optional(String.t()) => String.t()}

  @doc false
  # family_format/0 is the form of a family's id.
  @spec family_format() :: Regex.t()
  def family_format, do: @family

  @doc false
  # offered?/1 is whether the list offers `model`.
  @spec offered?(model) :: boolean
  def offered?(model), do: Map.get(model, "offered", true)

  @doc false
  # merge/2 is `models` after the list `newer`: the models of `newer`, and each model it
  # does not have, no longer offered.
  @spec merge(models, models) :: models
  def merge(models, newer) do
    models
    |> Map.new(fn {id, model} -> {id, Map.put(model, "offered", false)} end)
    |> Map.merge(newer)
  end

  @doc false
  # had/2 is the models of `newer`, a list as models.dev has it now, without those it does
  # not offer and `models` never had.
  @spec had(models, models) :: models
  def had(newer, models),
    do: Map.filter(newer, fn {id, model} -> offered?(model) or is_map_key(models, id) end)

  @doc false
  # families/2 is the newest model of each family of `models`, after `was`, those of the
  # list before.
  @spec families(models, families) :: families
  def families(models, was) do
    models
    |> Enum.filter(fn {_id, model} -> model["family"] end)
    |> Enum.group_by(fn {_id, model} -> model["family"] end)
    |> Enum.reduce(was, fn {family, models}, families ->
      case newest(models) do
        {:ok, id} -> Map.put(families, family, id)
        :none -> families
      end
    end)
  end

  defp newest(models) do
    ids = Enum.map(models, &elem(&1, 0))

    dated =
      for {id, %{"release_date" => date} = model} <- models,
          offered?(model),
          not String.ends_with?(id, "latest"),
          not Enum.any?(ids, &derived?(id, &1)),
          do: {date, id}

    case Enum.sort(dated, :desc) do
      [] -> :none
      [{date, _id}, {date, _other} | _older] -> :none
      [{_date, id} | _older] -> {:ok, id}
    end
  end

  # Whether `id` is a variant or a snapshot of the model `other`.
  defp derived?(id, id), do: false

  defp derived?(id, other) do
    suffix = String.replace_prefix(id, other, "")

    String.starts_with?(id, other) and not Regex.match?(@version, suffix) and
      (suffix =~ ~r/[A-Za-z]/ or match?({:ok, ^other, _date}, snapshot(id)))
  end

  @doc false
  # title/2 is the title that the Model field shows for the model `id`, which models.dev
  # names `name`: without the "(latest)" of an undated alias, which is a family's here, and
  # with the date of a dated snapshot.
  @spec title(String.t(), String.t()) :: String.t()
  def title(id, name) do
    title = String.replace(name, ~r/ \(latest\)\z/i, "")

    case date(id) do
      nil -> title
      date -> if String.contains?(title, date), do: title, else: "#{title} (#{date})"
    end
  end

  defp date(id) do
    case snapshot(id) do
      {:ok, _other, date} -> date
      :error -> nil
    end
  end

  # `{:ok, other, date}` for the id `other` followed by a date, else `:error`.
  defp snapshot(id) do
    with [suffix, year, month, day] <- Regex.run(@snapshot, id),
         date = "#{year}-#{month}-#{day}",
         {:ok, _date} <- Date.from_iso8601(date) do
      {:ok, binary_part(id, 0, byte_size(id) - byte_size(suffix)), date}
    else
      _no_date -> :error
    end
  end

  @doc false
  # name/2 is the name of the family `family`, whose newest model has the title `title`:
  # each word of its id as the title spells it, else capitalised.
  @spec name(String.t(), String.t()) :: String.t()
  def name(family, title) do
    words = Map.new(String.split(title, ~r/[^A-Za-z0-9.]+/), &{String.downcase(&1), &1})

    family
    |> String.split(["-", "_"], trim: true)
    |> Enum.map_join(" ", &Map.get(words, &1, String.capitalize(&1)))
  end
end
